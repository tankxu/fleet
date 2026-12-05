public import Foundation

/// A run of terminal cells on one viewport row that belongs to a detected path.
public struct TerminalWrappedPathSpan: Equatable, Sendable {
    /// Zero-based index into the rows handed to the finder.
    public let row: Int
    /// First terminal column covered by the fragment.
    public let startColumn: Int
    /// Column just past the last covered cell.
    public let endColumn: Int

    public init(row: Int, startColumn: Int, endColumn: Int) {
        self.row = row
        self.startColumn = startColumn
        self.endColumn = endColumn
    }

    /// Whether the span covers `column` on `row`.
    public func contains(row: Int, column: Int) -> Bool {
        row == self.row && column >= startColumn && column < endColumn
    }
}

/// A file path found under the pointer, possibly assembled from several rows.
public struct TerminalWrappedPathMatch: Equatable, Sendable {
    /// The joined text exactly as it appeared in the terminal.
    public let rawText: String
    /// The existing, standardized path the text resolved to.
    public let path: String
    /// The cells that make up the path, top row first.
    public let spans: [TerminalWrappedPathSpan]

    public init(rawText: String, path: String, spans: [TerminalWrappedPathSpan]) {
        self.rawText = rawText
        self.path = path
        self.spans = spans
    }

    /// Whether the path was split across more than one terminal row.
    public var isWrapped: Bool { spans.count > 1 }

    /// Whether any span covers the given cell.
    public func contains(row: Int, column: Int) -> Bool {
        spans.contains { $0.contains(row: row, column: column) }
    }
}

/// Finds the file path under a terminal cell, joining fragments that a program
/// broke across rows.
///
/// Ghostty's link matcher only joins a real (hard) line break when the upper
/// row ends on URL punctuation such as `-` or `/`. Terminal UIs like Claude
/// Code hard-wrap long tokens at an arbitrary character and indent the
/// continuation, so a long absolute path usually ends up as several unrelated
/// one-row matches. This finder works on the plain row text instead: it treats
/// the token under the pointer, the trailing token of each row above (while
/// the fragment starts its row), and the leading token of each row below
/// (while the fragment ends its row) as possible pieces of one path, and keeps
/// the longest combination that names an existing file. Requiring the joined
/// text to exist on disk is what makes the aggressive join safe.
public struct TerminalWrappedPathFinder: Sendable {
    /// The longest joined path text considered, in characters.
    public static let maximumPathLength = 4096

    private let resolver: TerminalPathResolver
    private let maximumRowsPerDirection: Int

    /// - Parameters:
    ///   - resolver: Resolves candidate text to an existing path.
    ///   - maximumRowsPerDirection: How many rows above and below the pointer
    ///     row may contribute fragments.
    public init(
        resolver: TerminalPathResolver = TerminalPathResolver(),
        maximumRowsPerDirection: Int = 8
    ) {
        self.resolver = resolver
        self.maximumRowsPerDirection = max(0, maximumRowsPerDirection)
    }

    /// Finds the path that covers `column` on `row`.
    ///
    /// - Parameters:
    ///   - rows: Plain text of consecutive terminal rows, one string per row.
    ///   - row: Index of the pointer row in `rows`.
    ///   - column: Terminal column of the pointer.
    ///   - cwd: Working directory for relative paths.
    /// - Returns: The longest existing path made of adjacent fragments, or nil.
    public func findPath(
        rows: [String],
        row: Int,
        column: Int,
        cwd: String?
    ) -> TerminalWrappedPathMatch? {
        guard rows.indices.contains(row), column >= 0 else { return nil }
        let tokenized = rows.map(TerminalRowTokens.init(text:))
        guard let anchorIndex = tokenized[row].tokens.firstIndex(where: {
            column >= $0.startColumn && column < $0.endColumn
        }) else { return nil }

        let anchor = Fragment(row: row, token: tokenized[row].tokens[anchorIndex])

        // Fragments above the pointer row, nearest first.
        var above: [Fragment] = []
        var tokenIndex = anchorIndex
        var currentRow = row
        while above.count < maximumRowsPerDirection,
              tokenIndex == 0,
              currentRow > 0,
              let previous = tokenized[currentRow - 1].tokens.last {
            currentRow -= 1
            above.append(Fragment(row: currentRow, token: previous))
            tokenIndex = tokenized[currentRow].tokens.count - 1
        }

        // Fragments below the pointer row, nearest first.
        var below: [Fragment] = []
        tokenIndex = anchorIndex
        currentRow = row
        while below.count < maximumRowsPerDirection,
              tokenIndex == tokenized[currentRow].tokens.count - 1,
              currentRow + 1 < tokenized.count,
              let next = tokenized[currentRow + 1].tokens.first {
            currentRow += 1
            below.append(Fragment(row: currentRow, token: next))
            tokenIndex = 0
        }

        var combinations: [[Fragment]] = []
        for aboveCount in 0...above.count {
            for belowCount in 0...below.count {
                let fragments = above.prefix(aboveCount).reversed() + [anchor] + below.prefix(belowCount)
                combinations.append(Array(fragments))
            }
        }
        // Longest text first, so a full path wins over an existing directory
        // prefix of itself; ties prefer fewer rows.
        combinations.sort { lhs, rhs in
            let lhsLength = lhs.reduce(0) { $0 + $1.token.text.count }
            let rhsLength = rhs.reduce(0) { $0 + $1.token.text.count }
            if lhsLength != rhsLength { return lhsLength > rhsLength }
            return lhs.count < rhs.count
        }

        for fragments in combinations {
            if let match = resolve(fragments, cwd: cwd) { return match }
        }

        // A path with spaces on one row ("…/Screenshot 2026-12-05 at 10.00.00.png").
        // Tried only after every space-free reading failed, so a real file named
        // by the hovered token alone always wins.
        for token in tokenized[row].spaceJoinedTokens(around: anchorIndex, maximumNeighbors: Self.maximumSpaceJoinedNeighbors)
        where token.text.contains("/") {
            if let match = resolve([Fragment(row: row, token: token)], cwd: cwd) { return match }
        }
        return nil
    }

    /// How many same-row tokens on each side a path with spaces may span.
    static let maximumSpaceJoinedNeighbors = 4

    /// The first reading of `fragments` that names an existing file.
    private func resolve(_ fragments: [Fragment], cwd: String?) -> TerminalWrappedPathMatch? {
        for reading in Self.readings(of: fragments) {
            let rawText = reading.map(\.token.text).joined()
            guard rawText.count <= Self.maximumPathLength else { continue }
            guard let path = resolver.resolveQuicklookPath(rawText, cwd: cwd) else { continue }
            return TerminalWrappedPathMatch(
                rawText: rawText,
                path: path,
                spans: reading.map {
                    TerminalWrappedPathSpan(
                        row: $0.row,
                        startColumn: $0.token.startColumn,
                        endColumn: $0.token.endColumn
                    )
                }
            )
        }
        return nil
    }

    /// `fragments` as written, then without text glued to the path's start
    /// ("保存到/tmp/a.png", "file=/tmp/a.png"), its end ("/tmp/a.png里"), or both.
    private static func readings(of fragments: [Fragment]) -> [[Fragment]] {
        guard !fragments.isEmpty else { return [] }
        let lastIndex = fragments.count - 1
        func replacing(_ fragments: [Fragment], at index: Int, with token: TerminalRowTokens.Token?) -> [Fragment]? {
            guard let token else { return nil }
            var copy = fragments
            copy[index] = Fragment(row: fragments[index].row, token: token)
            return copy
        }
        let noPrefix = replacing(fragments, at: 0, with: fragments[0].token.droppingNonPathPrefix())
        let noSuffix = replacing(fragments, at: lastIndex, with: fragments[lastIndex].token.droppingNonASCIISuffix())
        let neither = noPrefix.flatMap {
            replacing($0, at: lastIndex, with: $0[lastIndex].token.droppingNonASCIISuffix())
        }
        return [fragments] + [noPrefix, noSuffix, neither].compactMap { $0 }
    }

    private struct Fragment {
        let row: Int
        let token: TerminalRowTokens.Token
    }
}

/// Path-shaped tokens on one terminal row, with their cell columns.
struct TerminalRowTokens {
    struct Token {
        let text: String
        let startColumn: Int
        let endColumn: Int
        /// Whether exactly one space separates this token from the previous one.
        var followsSingleSpace = false

        /// The token without a leading run that cannot belong to an absolute
        /// path, when the rest starts one: "保存到/tmp/a.png" → "/tmp/a.png",
        /// "file=/tmp/a.png" → "/tmp/a.png". A prefix ending in an ASCII
        /// letter, digit, path punctuation ("dir/a.png"), or a space is kept.
        func droppingNonPathPrefix() -> Token? {
            let characters = Array(text)
            guard let start = characters.indices.first(where: { index in
                characters[index] == "/" ||
                    (characters[index] == "~" && index + 1 < characters.count && characters[index + 1] == "/")
            }), start > 0 else { return nil }
            let last = characters[start - 1]
            if last.isWhitespace || (last.isASCII && (last.isLetter || last.isNumber || "._-~/\\".contains(last))) {
                return nil
            }
            let width = characters[..<start].reduce(0) { $0 + $1.terminalCellWidth }
            return Token(text: String(characters[start...]), startColumn: startColumn + width, endColumn: endColumn)
        }

        /// The token without trailing non-ASCII text, such as CJK words or
        /// full-width punctuation glued to the end of a path.
        func droppingNonASCIISuffix() -> Token? {
            var characters = Array(text)
            var width = 0
            while let last = characters.last, !last.isASCII {
                width += last.terminalCellWidth
                characters.removeLast()
            }
            guard width > 0, !characters.isEmpty else { return nil }
            return Token(text: String(characters), startColumn: startColumn, endColumn: endColumn - width)
        }
    }

    let tokens: [Token]

    init(text: String) {
        var tokens: [Token] = []
        var current = ""
        var currentStart = 0
        var column = 0
        var gap = ""
        func finish(at column: Int) {
            var token = Token(text: current, startColumn: currentStart, endColumn: column)
            token.followsSingleSpace = !tokens.isEmpty && gap == " "
            tokens.append(token)
            current = ""
            gap = ""
        }
        for character in text {
            let width = character.terminalCellWidth
            if character.isTerminalPathTokenCharacter {
                if current.isEmpty { currentStart = column }
                current.append(character)
            } else {
                if !current.isEmpty { finish(at: column) }
                gap.append(character)
            }
            column += width
        }
        if !current.isEmpty { finish(at: column) }
        self.tokens = tokens
    }

    /// Tokens made by joining the token at `index` with up to
    /// `maximumNeighbors` single-space-separated neighbors on each side,
    /// longest first. The token itself alone is not included.
    func spaceJoinedTokens(around index: Int, maximumNeighbors: Int) -> [Token] {
        guard tokens.indices.contains(index) else { return [] }
        var lower = index
        while lower > 0, index - lower < maximumNeighbors, tokens[lower].followsSingleSpace { lower -= 1 }
        var upper = index
        while upper + 1 < tokens.count, upper - index < maximumNeighbors, tokens[upper + 1].followsSingleSpace { upper += 1 }
        var joined: [Token] = []
        for start in lower...index {
            for end in index...upper where start != end {
                joined.append(Token(
                    text: tokens[start...end].map(\.text).joined(separator: " "),
                    startColumn: tokens[start].startColumn,
                    endColumn: tokens[end].endColumn
                ))
            }
        }
        return joined.sorted { $0.text.count > $1.text.count }
    }
}

extension Character {
    /// Characters that end a path token in terminal output: whitespace,
    /// quotes, brackets that commonly wrap a path, and box-drawing glyphs that
    /// TUIs draw around tool output.
    private static let pathTokenDelimiters: Set<Character> = [
        "\"", "'", "`", "<", ">", "|", "(", ")", "[", "]", "{", "}",
        "“", "”", "‘", "’", "«", "»", "⎿", "⏺", "●", "•", "│", "┃", "╎",
        // Full-width punctuation that CJK prose puts right against a path.
        "、", "，", "。", "：", "；", "！", "？", "（", "）", "【", "】", "「", "」", "『", "』", "《", "》", "〈", "〉",
    ]

    var isTerminalPathTokenCharacter: Bool {
        if isWhitespace || Self.pathTokenDelimiters.contains(self) { return false }
        guard let scalar = unicodeScalars.first else { return false }
        if scalar.properties.generalCategory == .control { return false }
        // Box drawing and block elements frame TUI output; never part of a path.
        if (0x2500...0x259F).contains(scalar.value) { return false }
        return true
    }

    /// Number of terminal cells the character occupies.
    var terminalCellWidth: Int {
        guard let scalar = unicodeScalars.first else { return 1 }
        if scalar.properties.isEmojiPresentation { return 2 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}

/// Decides which terminal paths get an inline image preview.
public enum TerminalImagePathClassifier {
    /// Lowercased extensions that render as an image thumbnail.
    public static let previewableExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg", "pdf",
    ]

    /// Whether `path` names a file type that gets an image preview.
    public static func isPreviewableImagePath(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return !ext.isEmpty && previewableExtensions.contains(ext)
    }
}
