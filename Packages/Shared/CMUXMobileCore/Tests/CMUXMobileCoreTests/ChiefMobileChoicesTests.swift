import Foundation
import Testing
@testable import CMUXMobileCore

@Suite struct ChiefMobileChoicesTests {
    @Test func aChoicesBlockBecomesButtonsAndLeavesTheBody() {
        let parsed = ChiefMobileChoices(text: "Where should I deploy?\n\n```choices\n- Staging\n* Production\n1. Both\n2) Neither\n```")
        #expect(parsed.body == "Where should I deploy?")
        #expect(parsed.options == ["Staging", "Production", "Both", "Neither"])
    }

    @Test func textWithoutABlockIsUntouched() {
        let parsed = ChiefMobileChoices(text: "Plain reply\n```swift\nlet x = 1\n```")
        #expect(parsed.body == "Plain reply\n```swift\nlet x = 1\n```")
        #expect(parsed.options.isEmpty)
    }

    @Test func anUnclosedBlockIsHiddenWithoutButtons() {
        let parsed = ChiefMobileChoices(text: "Pick one\n```choices\n- Sta")
        #expect(parsed.body == "Pick one")
        #expect(parsed.options.isEmpty)
    }

    @Test func onlyTheLastBlockCounts() {
        let parsed = ChiefMobileChoices(text: "A\n```choices\n- Old\n```\nB\n```choices\n- New\n```")
        #expect(parsed.options == ["New"])
        #expect(parsed.body == "A\n```choices\n- Old\n```\nB")
    }

    @Test func activeChoicesComeFromTheLastIdleReply() {
        var transcript = ChiefMobileTranscript()
        let reply = ChiefMobileEntry(id: "r", kind: "chief", date: Date(), text: "Go?\n```choices\n- Yes\n- No\n```")
        transcript.apply(ChiefMobileSnapshot(revision: 1, isRunning: false, draft: "", entries: [reply], hasEarlier: false))
        #expect(transcript.activeChoices?.entryID == "r")
        #expect(transcript.activeChoices?.options == ["Yes", "No"])

        let answered = ChiefMobileEntry(id: "u", kind: "user", date: Date(), text: "Yes")
        transcript.apply(ChiefMobileChange(revision: 2, isRunning: true, draft: "", afterID: "r", entries: [answered]))
        #expect(transcript.activeChoices == nil)
    }
}
