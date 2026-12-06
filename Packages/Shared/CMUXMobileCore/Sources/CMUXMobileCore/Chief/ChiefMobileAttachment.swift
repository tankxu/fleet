import Foundation

/// A file the user sent to Chief, as a phone sees it. The bytes stay on the
/// Mac; an image's preview comes from ``ChiefMobileWire/attachmentThumbnailMethod``.
public struct ChiefMobileAttachment: Codable, Sendable, Equatable, Identifiable {
    /// The attachment's id on the Mac.
    public var id: String
    /// `image` or `file`.
    public var kind: String
    /// The original file name.
    public var name: String
    /// The stored size in bytes.
    public var size: Int64
    /// Whether the Mac has a thumbnail for it.
    public var hasThumbnail: Bool

    /// Creates an attachment.
    public init(id: String, kind: String, name: String, size: Int64, hasThumbnail: Bool) {
        self.id = id
        self.kind = kind
        self.name = name
        self.size = size
        self.hasThumbnail = hasThumbnail
    }

    /// Whether this is an image the model saw.
    public var isImage: Bool { kind == "image" }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case name
        case size
        case hasThumbnail = "has_thumbnail"
    }
}

/// Limits a phone applies before uploading, mirroring the Mac's.
public enum ChiefMobileAttachmentLimits {
    /// Attachments per message.
    public static let maxPerMessage = 10
    /// Largest image a phone uploads (it downscales photos first).
    public static let maxImageBytes: Int64 = 20 * 1024 * 1024
    /// Largest other file.
    public static let maxFileBytes: Int64 = 100 * 1024 * 1024
    /// Raw bytes per upload chunk; base64 keeps each RPC frame well under the 8 MB frame limit.
    public static let chunkBytes = 1024 * 1024
    /// Longest edge a phone scales photos to before upload.
    public static let photoMaxPixels = 2000
}
