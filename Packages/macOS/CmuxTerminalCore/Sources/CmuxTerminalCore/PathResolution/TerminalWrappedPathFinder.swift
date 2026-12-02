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
            let rawText = fragments.map(\.token.text).joined()
            guard rawText.count <= Self.maximumPathLength else { continue }
            guard let path = resolver.resolveQuicklookPath(rawText, cwd: cwd) else { continue }
            return TerminalWrappedPathMatch(
                rawText: rawText,
                path: path,
                spans: fragments.map {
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
    }

    let tokens: [Token]

    init(text: String) {
        var tokens: [Token] = []
        var current = ""
        var currentStart = 0
        var column = 0
        for character in text {
            let width = character.terminalCellWidth
            if character.isTerminalPathTokenCharacter {
                if current.isEmpty { currentStart = column }
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(Token(text: current, startColumn: currentStart, endColumn: column))
                current = ""
            }
            column += width
        }
        if !current.isEmpty {
            tokens.append(Token(text: current, startColumn: currentStart, endColumn: column))
        }
        self.tokens = tokens
    }
}

extension Character {
    /// Characters that end a path token in terminal output: whitespace,
    /// quotes, brackets that commonly wrap a path, and box-drawing glyphs that
    /// TUIs draw around tool output.
    private static let pathTokenDelimiters: Set<Character> = [
        "\"", "'", "`", "<", ">", "|", "(", ")", "[", "]", "{", "}",
        "“", "”", "‘", "’", "«", "»", "⎿", "⏺", "●", "•", "│", "┃", "╎",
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
