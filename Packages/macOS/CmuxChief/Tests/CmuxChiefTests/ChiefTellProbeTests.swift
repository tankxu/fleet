import CmuxChief
import Testing

@Suite("Chief tell delivery checks")
struct ChiefTellProbeTests {
    @Test("A submitted prompt matches the message despite whitespace and long-paste rewrites")
    func promptMatching() {
        #expect(ChiefTellProbe.promptMatches("run  the tests\n", sent: "run the tests"))
        #expect(ChiefTellProbe.promptMatches("[fleet] run the tests now", sent: "run the tests"))
        let long = String(repeating: "abcdefghij ", count: 12)
        #expect(ChiefTellProbe.promptMatches(String(long.prefix(70)) + " (truncated)", sent: long))
        #expect(!ChiefTellProbe.promptMatches("something else", sent: "run the tests"))
        #expect(!ChiefTellProbe.promptMatches("anything", sent: "  "))
    }

    @Test("Text left in Claude Code's input box is not submitted")
    func claudeInputBox() {
        let typed = """
        ⏺ Done.
        ╭──────────────────────────────────────╮
        │ > please rebase onto main and rerun  │
        │   the failing test                   │
        ╰──────────────────────────────────────╯
          ? for shortcuts
        """
        #expect(ChiefTellProbe.inputStillHolds("please rebase onto main and rerun the failing test", screen: typed))
        let cleared = """
        > please rebase onto main and rerun the failing test
        ⏺ Rebasing…
        ╭──────────────────────────────────────╮
        │ >                                    │
        ╰──────────────────────────────────────╯
        """
        #expect(!ChiefTellProbe.inputStillHolds("please rebase onto main and rerun the failing test", screen: cleared))
    }

    @Test("A collapsed paste placeholder and Codex's prompt count as held")
    func placeholderAndCodex() {
        #expect(ChiefTellProbe.inputStillHolds("x", screen: "│ > [Pasted text #1 +12 lines] │"))
        #expect(ChiefTellProbe.inputStillHolds("ship it", screen: "• Working\n\n› ship it\n"))
        #expect(!ChiefTellProbe.inputStillHolds("ship it", screen: "› ship it\n• Working (3s)\n\n› \n"))
    }
}
