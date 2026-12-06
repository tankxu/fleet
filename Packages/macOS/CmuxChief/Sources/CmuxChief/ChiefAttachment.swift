public import Foundation

/// A file the user sent to Chief, stored under the Chief home's attachments
/// directory. Images go to the model as images; every attachment's absolute
/// path also rides in the message text so Chief (and agents it hands work to)
/// can read the file.
public struct ChiefAttachment: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// An image the model sees (stored as PNG, JPEG, GIF or WebP).
        case image
        /// Any other file; Chief reads it from ``path``.
        case file
    }

    /// A lowercase UUID string.
    public var id: String
    public var kind: Kind
    /// The name the user saw (the original file name).
    public var name: String
    /// The stored file's absolute path.
    public var path: String
    /// The stored file's size in bytes.
    public var size: Int64
    /// A small JPEG preview of an image, if one was made.
    public var thumbnailPath: String?

    public init(id: String, kind: Kind, name: String, path: String, size: Int64, thumbnailPath: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.path = path
        self.size = size
        self.thumbnailPath = thumbnailPath
    }
}

/// Size, count and retention limits for attachments.
public struct ChiefAttachmentLimits: Sendable, Equatable {
    /// Attachments one message may carry.
    public var maxPerMessage: Int
    /// Largest image the user may send, before downscaling.
    public var maxImageBytes: Int64
    /// Largest other file the user may send.
    public var maxFileBytes: Int64
    /// Longest edge of an image handed to the model.
    public var modelImageMaxPixels: Int
    /// An image file the model gets stays under this (the API rejects larger ones).
    public var modelImageMaxBytes: Int64
    /// Longest edge of a thumbnail.
    public var thumbnailMaxPixels: Int
    /// Attachments older than this are deleted.
    public var retention: TimeInterval
    /// Past this total, the oldest attachments are deleted.
    public var maxTotalBytes: Int64

    public init(
        maxPerMessage: Int = 10,
        maxImageBytes: Int64 = 20 * 1024 * 1024,
        maxFileBytes: Int64 = 100 * 1024 * 1024,
        modelImageMaxPixels: Int = 2000,
        modelImageMaxBytes: Int64 = 3_750_000,
        thumbnailMaxPixels: Int = 320,
        retention: TimeInterval = 30 * 24 * 60 * 60,
        maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024
    ) {
        self.maxPerMessage = maxPerMessage
        self.maxImageBytes = maxImageBytes
        self.maxFileBytes = maxFileBytes
        self.modelImageMaxPixels = modelImageMaxPixels
        self.modelImageMaxBytes = modelImageMaxBytes
        self.thumbnailMaxPixels = thumbnailMaxPixels
        self.retention = retention
        self.maxTotalBytes = maxTotalBytes
    }

    public static let `default` = ChiefAttachmentLimits()
}

/// Why an attachment could not be added.
public enum ChiefAttachmentError: Error, Equatable, Sendable, CustomStringConvertible {
    case tooLarge(name: String, limit: Int64)
    case tooMany(limit: Int)
    case unreadable(name: String)

    public var description: String {
        switch self {
        case let .tooLarge(name, limit):
            let size = ChiefAttachmentText.byteCount(limit)
            return String(localized: "chief.attachment.error.tooLarge",
                          defaultValue: "\(name) is larger than \(size).", bundle: .module)
        case let .tooMany(limit):
            return String(localized: "chief.attachment.error.tooMany",
                          defaultValue: "A message can carry at most \(limit) attachments.", bundle: .module)
        case let .unreadable(name):
            return String(localized: "chief.attachment.error.unreadable",
                          defaultValue: "\(name) could not be read.", bundle: .module)
        }
    }
}

/// Text that tells Chief about a message's attachments.
public enum ChiefAttachmentText {
    /// A note listing each attachment's kind, name, size and absolute path, or nil without attachments.
    ///
    /// The note is in English like the rest of Chief's machine context; Chief
    /// answers in the user's language either way.
    public static func note(for attachments: [ChiefAttachment]) -> String? {
        guard !attachments.isEmpty else { return nil }
        var lines = ["[Attachments: the user sent these files. Images are also attached as images. Read other files with the Read tool; the paths are absolute.]"]
        for attachment in attachments {
            let kind = attachment.kind == .image ? "image" : "file"
            lines.append("- \(kind) \(attachment.name) (\(byteCount(attachment.size))): \(attachment.path)")
        }
        return lines.joined(separator: "\n")
    }

    /// A short human size such as "1.2 MB".
    public static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
