public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Stores the files the user sends to Chief: `<directory>/<yyyy-MM-dd>/<id>-<name>`,
/// with images downscaled for the model and a small JPEG thumbnail beside them.
///
/// Phone uploads arrive in chunks under `<directory>/.incoming/` and are
/// imported once complete. ``prune(now:)`` enforces the retention and total
/// size limits; the app runs it at launch and daily.
public struct ChiefAttachmentStore: Sendable {
    public let directory: URL
    public let limits: ChiefAttachmentLimits

    public init(directory: URL, limits: ChiefAttachmentLimits = .default) {
        self.directory = directory
        self.limits = limits
    }

    /// Where chunked uploads collect before they are imported.
    public var incomingDirectory: URL { directory.appendingPathComponent(".incoming", isDirectory: true) }

    // MARK: Import

    /// Copies a file into the store. Images the model can read become ``ChiefAttachment/Kind/image``.
    ///
    /// - Parameters:
    ///   - url: The file to copy.
    ///   - name: The name to show; defaults to the file's name.
    ///   - now: The date that picks the day directory.
    /// - Throws: ``ChiefAttachmentError`` when the file is too large or unreadable.
    public func importFile(at url: URL, name: String? = nil, now: Date = Date()) throws -> ChiefAttachment {
        let displayName = Self.sanitizedName(name ?? url.lastPathComponent)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw ChiefAttachmentError.unreadable(name: displayName)
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let id = UUID().uuidString.lowercased()
        let day = directory.appendingPathComponent(Self.dayName(now), isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)

        if let source = Self.imageSource(url) {
            guard size <= limits.maxImageBytes else {
                throw ChiefAttachmentError.tooLarge(name: displayName, limit: limits.maxImageBytes)
            }
            let stored = try storeModelImage(source, from: url, id: id, name: displayName, in: day)
            let thumbnail = day.appendingPathComponent("\(id).thumb.jpg")
            let madeThumbnail = Self.writeJPEG(source, maxPixels: limits.thumbnailMaxPixels, quality: 0.8, to: thumbnail)
            return ChiefAttachment(id: id, kind: .image, name: displayName, path: stored.path,
                                   size: Self.fileSize(stored), thumbnailPath: madeThumbnail ? thumbnail.path : nil)
        }

        guard size <= limits.maxFileBytes else {
            throw ChiefAttachmentError.tooLarge(name: displayName, limit: limits.maxFileBytes)
        }
        let destination = day.appendingPathComponent("\(id)-\(displayName)")
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw ChiefAttachmentError.unreadable(name: displayName)
        }
        return ChiefAttachment(id: id, kind: .file, name: displayName, path: destination.path, size: size)
    }

    /// Stores bytes (a pasted screenshot, a finished upload) as a file named `name`.
    public func importData(_ data: Data, name: String, now: Date = Date()) throws -> ChiefAttachment {
        let displayName = Self.sanitizedName(name)
        let scratch = incomingDirectory.appendingPathComponent("\(UUID().uuidString.lowercased())-\(displayName)")
        try FileManager.default.createDirectory(at: incomingDirectory, withIntermediateDirectories: true)
        try data.write(to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try importFile(at: scratch, name: displayName, now: now)
    }

    // MARK: Chunked uploads

    /// Appends one chunk of an upload. Chunks must arrive in order; `offset` guards against a repeat or a gap.
    ///
    /// - Returns: The bytes received so far.
    public func appendUploadChunk(uploadID: String, offset: Int64, data: Data) throws -> Int64 {
        guard Self.isSafeID(uploadID) else { throw ChiefAttachmentError.unreadable(name: uploadID) }
        try FileManager.default.createDirectory(at: incomingDirectory, withIntermediateDirectories: true)
        let url = incomingDirectory.appendingPathComponent("upload-\(uploadID)")
        let current = Self.fileSize(url)
        guard offset == current else { throw ChiefAttachmentError.unreadable(name: uploadID) }
        guard current + Int64(data.count) <= max(limits.maxImageBytes, limits.maxFileBytes) else {
            try? FileManager.default.removeItem(at: url)
            throw ChiefAttachmentError.tooLarge(name: uploadID, limit: max(limits.maxImageBytes, limits.maxFileBytes))
        }
        if current == 0 {
            try data.write(to: url)
        } else {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
        return current + Int64(data.count)
    }

    /// Imports a completed upload as `name` and removes its scratch file.
    public func finishUpload(uploadID: String, name: String, now: Date = Date()) throws -> ChiefAttachment {
        guard Self.isSafeID(uploadID) else { throw ChiefAttachmentError.unreadable(name: name) }
        let url = incomingDirectory.appendingPathComponent("upload-\(uploadID)")
        defer { try? FileManager.default.removeItem(at: url) }
        // Give the scratch file the real name's extension so images are recognized.
        let named = incomingDirectory.appendingPathComponent("\(uploadID)-\(Self.sanitizedName(name))")
        try? FileManager.default.removeItem(at: named)
        guard (try? FileManager.default.moveItem(at: url, to: named)) != nil else {
            throw ChiefAttachmentError.unreadable(name: name)
        }
        defer { try? FileManager.default.removeItem(at: named) }
        return try importFile(at: named, name: name, now: now)
    }

    // MARK: Cleanup

    /// Deletes attachments older than the retention, then the oldest until the
    /// total fits, and uploads abandoned for over an hour.
    ///
    /// - Returns: How many files were deleted.
    @discardableResult
    public func prune(now: Date = Date()) -> Int {
        let fm = FileManager.default
        var removed = 0
        if let incoming = try? fm.contentsOfDirectory(at: incomingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in incoming where now.timeIntervalSince(Self.modified(url)) > 3600 {
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
        }
        guard let days = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter({ $0.lastPathComponent != ".incoming" && $0.hasDirectoryPath }) else { return removed }
        var files: [(url: URL, date: Date, size: Int64)] = []
        for day in days {
            let contents = (try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for url in contents {
                let date = Self.modified(url)
                if now.timeIntervalSince(date) > limits.retention {
                    if (try? fm.removeItem(at: url)) != nil { removed += 1 }
                } else {
                    files.append((url, date, Self.fileSize(url)))
                }
            }
        }
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        for file in files.sorted(by: { $0.date < $1.date }) where total > limits.maxTotalBytes {
            if (try? fm.removeItem(at: file.url)) != nil {
                removed += 1
                total -= file.size
            }
        }
        for day in days where ((try? fm.contentsOfDirectory(atPath: day.path)) ?? []).isEmpty {
            try? fm.removeItem(at: day)
        }
        return removed
    }

    // MARK: Images

    /// The image as the model gets it: the original when it is already a
    /// format and size the model takes, otherwise a downscaled PNG (from PNG)
    /// or JPEG, re-encoded smaller if it is still over the byte limit.
    private func storeModelImage(_ source: CGImageSource, from url: URL, id: String, name: String, in day: URL) throws -> URL {
        let type = CGImageSourceGetType(source) as String? ?? ""
        let modelTypes: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.webP.identifier]
        let (width, height) = Self.pixelSize(source)
        let base = (name as NSString).deletingPathExtension
        if modelTypes.contains(type), max(width, height) <= limits.modelImageMaxPixels,
           Self.fileSize(url) <= limits.modelImageMaxBytes {
            let destination = day.appendingPathComponent("\(id)-\(name)")
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        }
        if type == UTType.png.identifier {
            let destination = day.appendingPathComponent("\(id)-\(base).png")
            if Self.writeImage(source, maxPixels: limits.modelImageMaxPixels, type: .png, quality: nil, to: destination),
               Self.fileSize(destination) <= limits.modelImageMaxBytes {
                return destination
            }
            try? FileManager.default.removeItem(at: destination)
        }
        let destination = day.appendingPathComponent("\(id)-\(base).jpg")
        for quality in [0.85, 0.7, 0.5] {
            guard Self.writeImage(source, maxPixels: limits.modelImageMaxPixels, type: .jpeg, quality: quality, to: destination) else {
                throw ChiefAttachmentError.unreadable(name: name)
            }
            if Self.fileSize(destination) <= limits.modelImageMaxBytes { break }
        }
        return destination
    }

    /// An image source for files ImageIO decodes as images (not PDFs, which stay files).
    static func imageSource(_ url: URL) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?,
              let utType = UTType(type), utType.conforms(to: .image), !utType.conforms(to: .pdf),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return source
    }

    static func pixelSize(_ source: CGImageSource) -> (Int, Int) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 {
            swap(&width, &height)
        }
        return (width, height)
    }

    @discardableResult
    static func writeJPEG(_ source: CGImageSource, maxPixels: Int, quality: Double, to url: URL) -> Bool {
        writeImage(source, maxPixels: maxPixels, type: .jpeg, quality: quality, to: url)
    }

    /// Writes the first frame, scaled so its longest edge is at most `maxPixels`, with EXIF orientation applied.
    static func writeImage(_ source: CGImageSource, maxPixels: Int, type: UTType, quality: Double?, to url: URL) -> Bool {
        let (width, height) = pixelSize(source)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(width, height, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return false
        }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    // MARK: Helpers

    /// A file name without path separators or control characters, at most 100 characters.
    static func sanitizedName(_ name: String) -> String {
        let cleaned = name.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" || scalar == "\\" || CharacterSet.controlCharacters.contains(scalar) {
                return "_"
            }
            return Character(scalar)
        }
        var result = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix(".") { result.removeFirst() }
        if result.isEmpty { result = "attachment" }
        if result.count > 100 {
            let ext = (result as NSString).pathExtension
            let stem = String((result as NSString).deletingPathExtension.prefix(ext.isEmpty ? 100 : 90))
            result = ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        return result
    }

    static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// The day directory's name, `yyyy-MM-dd` in the local calendar day.
    static func dayName(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
