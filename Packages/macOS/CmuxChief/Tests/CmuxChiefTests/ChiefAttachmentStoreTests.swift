import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CmuxChief

@Suite("Chief attachments")
struct ChiefAttachmentStoreTests {
    private func makeStore(_ limits: ChiefAttachmentLimits = .default) -> (ChiefAttachmentStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chief-attachments-\(UUID().uuidString)", isDirectory: true)
        return (ChiefAttachmentStore(directory: root, limits: limits), root)
    }

    private func writePNG(width: Int, height: Int, to url: URL) throws {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func pixelSize(_ path: String) -> (Int, Int) {
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
        return ChiefAttachmentStore.pixelSize(source)
    }

    @Test("a large image is downscaled for the model and gets a thumbnail")
    func downscalesImage() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("wide.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writePNG(width: 3000, height: 1000, to: source)

        let attachment = try store.importFile(at: source)

        #expect(attachment.kind == .image)
        #expect(attachment.name == "wide.png")
        #expect(attachment.path.hasPrefix(root.path))
        let (width, height) = pixelSize(attachment.path)
        #expect(max(width, height) == 2000)
        let thumbnail = try #require(attachment.thumbnailPath)
        let (tw, th) = pixelSize(thumbnail)
        #expect(max(tw, th) == 320)
    }

    @Test("a small image the model takes is stored as is")
    func keepsSmallImage() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("small.png")
        try writePNG(width: 400, height: 300, to: source)

        let attachment = try store.importFile(at: source)

        #expect(attachment.kind == .image)
        #expect(attachment.path.hasSuffix("-small.png"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: attachment.path)) == Data(contentsOf: source))
    }

    @Test("other files are copied and listed with their absolute path")
    func copiesFile() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let attachment = try store.importData(Data("hello".utf8), name: "notes/report.txt")

        #expect(attachment.kind == .file)
        #expect(attachment.name == "notes_report.txt")
        #expect(attachment.size == 5)
        #expect(try String(contentsOfFile: attachment.path, encoding: .utf8) == "hello")
        let note = try #require(ChiefAttachmentText.note(for: [attachment]))
        #expect(note.contains("file notes_report.txt"))
        #expect(note.contains(attachment.path))
        #expect(ChiefAttachmentText.note(for: []) == nil)
    }

    @Test("files over the limit are refused")
    func refusesLargeFile() {
        var limits = ChiefAttachmentLimits.default
        limits.maxFileBytes = 4
        let (store, root) = makeStore(limits)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: ChiefAttachmentError.tooLarge(name: "big.bin", limit: 4)) {
            _ = try store.importData(Data(count: 10), name: "big.bin")
        }
    }

    @Test("chunked uploads assemble in order and refuse a gap")
    func chunkedUpload() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        #expect(try store.appendUploadChunk(uploadID: id, offset: 0, data: Data("hel".utf8)) == 3)
        #expect(throws: (any Error).self) {
            _ = try store.appendUploadChunk(uploadID: id, offset: 7, data: Data("x".utf8))
        }
        #expect(try store.appendUploadChunk(uploadID: id, offset: 3, data: Data("lo".utf8)) == 5)
        let attachment = try store.finishUpload(uploadID: id, name: "greeting.txt")
        #expect(try String(contentsOfFile: attachment.path, encoding: .utf8) == "hello")
        #expect(!FileManager.default.fileExists(atPath: store.incomingDirectory.appendingPathComponent("upload-\(id)").path))
        #expect(throws: (any Error).self) {
            _ = try store.appendUploadChunk(uploadID: "../escape", offset: 0, data: Data())
        }
    }

    @Test("prune deletes expired attachments, then the oldest over the size limit")
    func prune() throws {
        var limits = ChiefAttachmentLimits.default
        limits.maxTotalBytes = 10
        let (store, root) = makeStore(limits)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let expired = try store.importData(Data(count: 4), name: "expired.bin", now: now)
        let older = try store.importData(Data(count: 6), name: "older.bin", now: now)
        let newer = try store.importData(Data(count: 6), name: "newer.bin", now: now)
        func age(_ path: String, days: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)],
                                                  ofItemAtPath: path)
        }
        try age(expired.path, days: 31)
        try age(older.path, days: 2)
        try age(newer.path, days: 1)

        let removed = store.prune(now: now)

        #expect(removed == 2)
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        #expect(!FileManager.default.fileExists(atPath: older.path))
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }
}
