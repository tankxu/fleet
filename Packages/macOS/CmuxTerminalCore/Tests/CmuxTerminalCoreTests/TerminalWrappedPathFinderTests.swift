import CmuxTerminalCore
import Foundation
import Testing

/// Covers joining file paths that a terminal UI hard-wrapped across rows, the
/// case Ghostty's per-row link matcher only recognizes one fragment of.
@Suite("Terminal wrapped path finder")
struct TerminalWrappedPathFinderTests {
    // Shaped like Claude Code's scratchpad paths, but rooted outside /private
    // so NSString path standardization never consults the real file system.
    private static let claudeScratchPath =
        "/Volumes/fixture/tmp/claude-501/-Users-Shared-LocalDev-4seas-dish-recognition/" +
        "5bdf1039-0b2c-44ff-8ba5-078b6130fcdf/scratchpad/shots/key.png"

    private static func finder(existing: Set<String>) -> TerminalWrappedPathFinder {
        TerminalWrappedPathFinder(resolver: TerminalPathResolver(fileExists: { existing.contains($0) }))
    }

    /// Splits `text` into rows the way Ink-style TUIs do: the first row gets a
    /// prefix, continuation rows are indented, and the break lands mid-token.
    private static func hardWrap(_ text: String, prefix: String, indent: String, width: Int) -> [String] {
        var rows: [String] = []
        var remaining = Substring(text)
        var lead = prefix
        while !remaining.isEmpty {
            let room = width - lead.count
            rows.append(lead + remaining.prefix(room))
            remaining = remaining.dropFirst(room)
            lead = indent
        }
        return rows
    }

    @Test("Hovering any row of a hard-wrapped Claude Code path resolves the whole path")
    func joinsHardWrappedRowsFromEveryRow() throws {
        let rows = ["⏺ Saved the screenshot:"]
            + Self.hardWrap(Self.claudeScratchPath, prefix: "  ⎿  ", indent: "     ", width: 48)
            + ["", "> "]
        let finder = Self.finder(existing: [Self.claudeScratchPath, "/Volumes/fixture/tmp", "/Volumes/fixture/tmp/claude-501"])
        let pathRows = Array(1..<(rows.count - 2))
        #expect(pathRows.count >= 3)

        for row in pathRows {
            let match = try #require(finder.findPath(rows: rows, row: row, column: 10, cwd: nil))
            #expect(match.path == Self.claudeScratchPath)
            #expect(match.rawText == Self.claudeScratchPath)
            #expect(match.isWrapped)
            #expect(match.spans.map(\.row) == pathRows)
            #expect(match.spans.first?.startColumn == 5)
            #expect(match.spans.dropFirst().allSatisfy { $0.startColumn == 5 })
        }
    }

    @Test("A break after a letter, not punctuation, still joins")
    func joinsBreakInsideWord() throws {
        let path = "/tmp/screens/2026-12-02/final-render.png"
        let rows = ["/tmp/screens/2026-12-02/fin", "al-render.png"]
        let match = try #require(Self.finder(existing: [path]).findPath(rows: rows, row: 1, column: 2, cwd: nil))
        #expect(match.path == path)
        #expect(match.spans == [
            TerminalWrappedPathSpan(row: 0, startColumn: 0, endColumn: 27),
            TerminalWrappedPathSpan(row: 1, startColumn: 0, endColumn: 13),
        ])
    }

    @Test("The full path wins over an existing directory prefix")
    func prefersLongestExistingPath() throws {
        let rows = ["  ⎿  /tmp/shots/", "     key.png"]
        let finder = Self.finder(existing: ["/tmp/shots", "/tmp/shots/key.png"])
        let match = try #require(finder.findPath(rows: rows, row: 0, column: 8, cwd: nil))
        #expect(match.path == "/tmp/shots/key.png")
    }

    @Test("Unrelated next-row text is not joined when the joined path does not exist")
    func doesNotJoinUnrelatedRows() throws {
        let rows = ["wrote /tmp/a.png", "done"]
        let match = try #require(Self.finder(existing: ["/tmp/a.png"]).findPath(rows: rows, row: 0, column: 8, cwd: nil))
        #expect(match.path == "/tmp/a.png")
        #expect(!match.isWrapped)
    }

    @Test("Rows are only joined through a fragment that starts or ends its row")
    func requiresFragmentsAtRowEdges() {
        // "/tmp/a" is followed by more text on its row, so it cannot continue
        // onto the next row even though the concatenation would exist.
        let rows = ["/tmp/a then", "b.png"]
        let match = Self.finder(existing: ["/tmp/ab.png"]).findPath(rows: rows, row: 0, column: 2, cwd: nil)
        #expect(match == nil)
    }

    @Test("Trailing sentence punctuation and wrapping parentheses are excluded")
    func trimsPunctuationAndBrackets() throws {
        let rows = ["Read(/tmp/shots/ke", "y.png)."]
        let match = try #require(Self.finder(existing: ["/tmp/shots/key.png"]).findPath(rows: rows, row: 1, column: 1, cwd: nil))
        #expect(match.path == "/tmp/shots/key.png")
        #expect(match.spans.first == TerminalWrappedPathSpan(row: 0, startColumn: 5, endColumn: 18))
    }

    @Test("Relative paths resolve against the working directory")
    func resolvesRelativePaths() throws {
        let rows = ["see out/render", "s/frame.png"]
        let match = try #require(
            Self.finder(existing: ["/work/out/renders/frame.png"]).findPath(rows: rows, row: 0, column: 6, cwd: "/work")
        )
        #expect(match.path == "/work/out/renders/frame.png")
    }

    @Test("Whitespace under the pointer or a missing file yields no match")
    func noMatchCases() {
        let finder = Self.finder(existing: [])
        #expect(finder.findPath(rows: ["/tmp/missing.png"], row: 0, column: 3, cwd: nil) == nil)
        #expect(finder.findPath(rows: ["a   /tmp/x.png"], row: 0, column: 2, cwd: nil) == nil)
        #expect(finder.findPath(rows: ["a"], row: 3, column: 0, cwd: nil) == nil)
    }

    @Test("Wide characters before the path shift its columns")
    func wideCharacterColumns() throws {
        let rows = ["截图 /tmp/a.png"]
        let match = try #require(Self.finder(existing: ["/tmp/a.png"]).findPath(rows: rows, row: 0, column: 6, cwd: nil))
        #expect(match.spans == [TerminalWrappedPathSpan(row: 0, startColumn: 5, endColumn: 15)])
        #expect(Self.finder(existing: ["/tmp/a.png"]).findPath(rows: rows, row: 0, column: 3, cwd: nil) == nil)
    }

    @Test("CJK text and full-width punctuation glued to a path are not part of it")
    func separatesGluedCJKText() throws {
        let finder = Self.finder(existing: ["/tmp/a.png", "/tmp/b.png"])
        for (row, column) in [("截图已保存：/tmp/a.png，请查看", 15), ("保存到/tmp/a.png里", 10), ("file=/tmp/a.png", 8)] {
            let match = try #require(finder.findPath(rows: [row], row: 0, column: column, cwd: nil), "\(row)")
            #expect(match.path == "/tmp/a.png")
        }
        let glued = try #require(finder.findPath(rows: ["保存到/tmp/a.png里"], row: 0, column: 10, cwd: nil))
        #expect(glued.spans == [TerminalWrappedPathSpan(row: 0, startColumn: 6, endColumn: 16)])
    }

    @Test("Each of several image paths in one output resolves on its own")
    func resolvesEveryPathOfAList() throws {
        let paths = ["/tmp/shots/one.png", "/tmp/shots/two.png", "/tmp/shots/three.png"]
        let finder = Self.finder(existing: Set(paths))
        let rows = [
            "⏺ 截图：/tmp/shots/one.png、/tmp/shots/two.png",
            "  - /tmp/shots/three.png",
        ]
        let first = try #require(finder.findPath(rows: rows, row: 0, column: 12, cwd: nil))
        #expect(first.path == paths[0])
        let second = try #require(finder.findPath(rows: rows, row: 0, column: 32, cwd: nil))
        #expect(second.path == paths[1])
        let third = try #require(finder.findPath(rows: rows, row: 1, column: 8, cwd: nil))
        #expect(third.path == paths[2])
        #expect(!first.isWrapped && !second.isWrapped && !third.isWrapped)
    }

    @Test("A path with spaces on one row resolves from any of its words")
    func joinsSpacesWithinRow() throws {
        let path = "/Users/me/Desktop/Screenshot 2026-12-05 at 10.00.00.png"
        let finder = Self.finder(existing: [path])
        let row = "Saved \(path) just now"
        for column in [8, 36, 44, 52] {
            let match = try #require(finder.findPath(rows: [row], row: 0, column: column, cwd: nil), "column \(column)")
            #expect(match.path == path)
            #expect(match.spans == [TerminalWrappedPathSpan(row: 0, startColumn: 6, endColumn: 6 + path.count)])
        }
        #expect(finder.findPath(rows: [row], row: 0, column: 1, cwd: nil) == nil)
    }

    @Test("A hovered token that exists alone wins over a space-joined reading")
    func prefersTokenOverSpaceJoin() throws {
        let finder = Self.finder(existing: ["/tmp/a.png", "/tmp/a.png /tmp/b.png"])
        let match = try #require(finder.findPath(rows: ["/tmp/a.png /tmp/b.png"], row: 0, column: 3, cwd: nil))
        #expect(match.path == "/tmp/a.png")
    }

    @Test(
        "Image classification follows the file extension",
        arguments: [
            ("/a/key.png", true), ("/a/KEY.JPG", true), ("/a/b.jpeg", true), ("/a/b.gif", true),
            ("/a/b.webp", true), ("/a/b.heic", true), ("/a/b.tiff", true), ("/a/b.bmp", true),
            ("/a/b.svg", true), ("/a/b.pdf", true), ("/a/b.swift", false), ("/a/png", false),
            ("/a/b.png.txt", false), ("/a/.png", false),
        ]
    )
    func imageClassification(path: String, expected: Bool) {
        #expect(TerminalImagePathClassifier.isPreviewableImagePath(path) == expected)
    }
}
