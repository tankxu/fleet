public import Foundation

/// An image a chat message points at: a local file or a web URL.
public enum ChiefImageReference: Hashable, Sendable {
    /// An absolute, tilde-expanded file path.
    case file(String)
    /// An `http` or `https` URL.
    case remote(URL)

    /// The path or URL as text, for tooltips and Copy.
    public var displayString: String {
        switch self {
        case .file(let path): return path
        case .remote(let url): return url.absoluteString
        }
    }

    /// The last path component, for captions.
    public var fileName: String {
        switch self {
        case .file(let path): return (path as NSString).lastPathComponent
        case .remote(let url): return url.lastPathComponent.isEmpty ? (url.host ?? url.absoluteString) : url.lastPathComponent
        }
    }
}

/// Finds the images a chat message mentions so the chat can show them inline.
///
/// Recognizes absolute paths (`/private/tmp/shot.png`, `~/Desktop/a.jpg`),
/// `file://` URLs, and `http(s)` URLs whose path ends in an image extension,
/// whether bare, in Markdown links or images, or in code spans. A code span
/// that is exactly one path may contain spaces (macOS screenshot names); a bare
/// path ends at the first space. The text is not checked against the disk:
/// a missing file is still a reference, and the chat shows it as missing.
public enum ChiefImageReferences {
    /// Lowercased extensions that count as images.
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg",
    ]

    /// The most references one message yields.
    public static let maximumCount = 24

    /// The image references in `text`, in order of first appearance, without duplicates.
    public static func extract(from text: String) -> [ChiefImageReference] {
        guard text.contains(".") else { return [] }
        var found: [(offset: Int, reference: ChiefImageReference)] = []
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var claimed: [NSRange] = []

        func overlapsClaimed(_ range: NSRange) -> Bool {
            claimed.contains { NSIntersectionRange($0, range).length > 0 }
        }

        // Code spans holding exactly one path keep their spaces.
        for match in codeSpanPattern.matches(in: text, range: whole) {
            let inner = match.range(at: 1)
            let content = ns.substring(with: inner).trimmingCharacters(in: .whitespaces)
            guard content.hasPrefix("/") || content.hasPrefix("~/"),
                  !content.contains("\n"),
                  hasImageExtension(content) else { continue }
            found.append((inner.location, .file(expand(content))))
            claimed.append(inner)
        }

        for match in urlPattern.matches(in: text, range: whole) where !overlapsClaimed(match.range) {
            let raw = trimmingTrailingPunctuation(ns.substring(with: match.range))
            guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { continue }
            claimed.append(match.range)
            if scheme == "file" {
                guard hasImageExtension(url.path) else { continue }
                found.append((match.range.location, .file(url.path)))
            } else if scheme == "http" || scheme == "https", url.host != nil, hasImageExtension(url.path) {
                found.append((match.range.location, .remote(url)))
            }
        }

        for match in pathPattern.matches(in: text, range: whole) where !overlapsClaimed(match.range) {
            let raw = ns.substring(with: match.range)
            found.append((match.range.location, .file(expand(raw))))
        }

        var seen: Set<ChiefImageReference> = []
        var references: [ChiefImageReference] = []
        for item in found.sorted(by: { $0.offset < $1.offset }) where seen.insert(item.reference).inserted {
            references.append(item.reference)
            if references.count == maximumCount { break }
        }
        return references
    }

    // MARK: - Matching

    private static let extensionAlternation = imageExtensions.sorted { $0.count > $1.count }.joined(separator: "|")

    /// `` `…` `` spans; group 1 is the content.
    private static let codeSpanPattern = try! NSRegularExpression(pattern: "`([^`\\n]+)`")

    /// URLs up to whitespace or a character that commonly wraps them.
    private static let urlPattern = try! NSRegularExpression(
        pattern: "(?i)\\b(?:https?|file)://[^\\s<>\"'`()\\[\\]{}|，。、；！？（）【】「」《》]+"
    )

    /// A bare absolute or home-relative path ending in an image extension (not
    /// "a.png.bak"). It may start right after CJK text ("保存到/tmp/a.png") but
    /// not inside a word, a relative path, or a URL.
    private static let pathPattern = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9._~:/\\\\-])(?:~|/)[^\\s<>\"'`()\\[\\]{}|*，。、；：！？（）【】「」《》]*?\\.(?i:\(extensionAlternation))(?![A-Za-z0-9_]|\\.[A-Za-z0-9])"
    )

    private static func hasImageExtension(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return !ext.isEmpty && imageExtensions.contains(ext)
    }

    private static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    private static func trimmingTrailingPunctuation(_ text: String) -> String {
        var text = Substring(text)
        while let last = text.last, ".,;:!?".contains(last) {
            text = text.dropLast()
        }
        return String(text)
    }
}
