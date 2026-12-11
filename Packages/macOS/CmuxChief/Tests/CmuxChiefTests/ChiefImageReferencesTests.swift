import CmuxChief
import Foundation
import Testing

@Suite("Chief image references")
struct ChiefImageReferencesTests {
    @Test("Absolute paths, glued CJK text and several images in one message")
    func findsEveryImagePath() {
        let text = """
        截图在这里：/private/tmp/cmux-shot-1.png，还有 /private/tmp/cmux-shot-2.JPG。
        对比图保存到/tmp/compare.webp里
        """
        #expect(ChiefImageReferences.extract(from: text) == [
            .file("/private/tmp/cmux-shot-1.png"),
            .file("/private/tmp/cmux-shot-2.JPG"),
            .file("/tmp/compare.webp"),
        ])
    }

    @Test("Image URLs, file URLs and Markdown images")
    func findsURLs() throws {
        let text = "See ![chart](https://example.com/a/chart.png?raw=1) and file:///tmp/x%20y.png, plus https://example.com/page."
        #expect(ChiefImageReferences.extract(from: text) == [
            .remote(try #require(URL(string: "https://example.com/a/chart.png?raw=1"))),
            .file("/tmp/x y.png"),
        ])
    }

    @Test("A code span holding one path keeps its spaces; a home path expands")
    func codeSpansAndTilde() {
        let text = "Saved `/Users/me/Desktop/Screenshot 2026-12-05 at 10.00.00.png` and ~/Pictures/b.gif"
        let home = NSHomeDirectory()
        #expect(ChiefImageReferences.extract(from: text) == [
            .file("/Users/me/Desktop/Screenshot 2026-12-05 at 10.00.00.png"),
            .file(home + "/Pictures/b.gif"),
        ])
    }

    @Test("Duplicates, non-images, relative paths and URL tails are ignored")
    func ignoresNonImages() {
        let text = """
        /tmp/a.png again /tmp/a.png; notes in /tmp/readme.md, rel/b.png, \
        https://example.com/img/c.png, /tmp/d.png.bak, word/tmp/e.png
        """
        #expect(ChiefImageReferences.extract(from: text) == [
            .file("/tmp/a.png"),
            .remote(URL(string: "https://example.com/img/c.png")!),
        ])
    }

    @Test("Text without images yields nothing")
    func plainText() {
        #expect(ChiefImageReferences.extract(from: "开一个新 aether 任务").isEmpty)
        #expect(ChiefImageReferences.extract(from: "Version 1.2.3 is out.").isEmpty)
    }

    @Test("The count is capped")
    func capped() {
        let text = (0..<40).map { "/tmp/s\($0).png" }.joined(separator: " ")
        #expect(ChiefImageReferences.extract(from: text).count == ChiefImageReferences.maximumCount)
    }
}
