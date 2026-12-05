import CmuxChief
import Testing

@Suite("Chief choices")
struct ChiefChoicesTests {
    @Test("A choices block becomes buttons and leaves the body")
    func parsesBlock() {
        let parsed = ChiefChoices.parse("""
        aether 用 claude 还是 codex 开？
        ```choices
        - claude
        - codex
        ```
        """)
        #expect(parsed.body == "aether 用 claude 还是 codex 开？")
        #expect(parsed.options == ["claude", "codex"])
    }

    @Test("Numbered markers, blank lines and duplicates are cleaned; text after the block stays")
    func cleansOptions() {
        let parsed = ChiefChoices.parse("Pick one:\n~~~choices\n1. Staging\n\n2) Production\nStaging\n~~~\nOr tell me another target.")
        #expect(parsed.options == ["Staging", "Production"])
        #expect(parsed.body == "Pick one:\nOr tell me another target.")
    }

    @Test("Only the last choices block counts; other code blocks are untouched")
    func lastBlockOnly() {
        let text = "```swift\nlet a = 1\n```\n```choices\nA\n```\nthen\n```Choices\nB\nC\n```"
        let parsed = ChiefChoices.parse(text)
        #expect(parsed.options == ["B", "C"])
        #expect(parsed.body.contains("```swift\nlet a = 1\n```"))
        #expect(parsed.body.contains("```choices\nA\n```"))
    }

    @Test("A block still streaming is hidden but offers nothing yet")
    func unterminated() {
        let parsed = ChiefChoices.parse("Which one?\n```choices\n- A\n- B")
        #expect(parsed.body == "Which one?")
        #expect(parsed.options.isEmpty)
    }

    @Test("Plain replies, oversize options and the cap")
    func edges() {
        #expect(ChiefChoices.parse("No options here.") == ChiefChoices(body: "No options here.", options: []))
        let long = String(repeating: "x", count: ChiefChoices.maximumOptionLength + 1)
        let oversize = "Q\n```choices\n\(long)\n```"
        #expect(ChiefChoices.parse(oversize) == ChiefChoices(body: oversize, options: []))
        let many = "Q\n```choices\n" + (1...12).map { "o\($0)" }.joined(separator: "\n") + "\n```"
        #expect(ChiefChoices.parse(many).options.count == ChiefChoices.maximumOptions)
    }
}
