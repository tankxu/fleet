@testable import CmuxAgentChatUI
import Testing

@Suite struct ChatTranscriptFollowStateTests {
    /// The reported bug: after switching apps the transcript reloads and must
    /// land at the newest message again, not at the top.
    @Test func reloadKeepsFollowingWhenUserWasAtBottom() {
        var state = ChatTranscriptFollowState()
        state.transcriptCleared(visibleRowID: "m10")
        #expect(state.followsTail)
        #expect(state.takeReadingAnchor(availableRowIDs: ["m10"]) == nil)
    }

    @Test func userScrollingUpStopsFollowing() {
        var state = ChatTranscriptFollowState()
        state.userBeganScrolling()
        state.userEndedScrolling(atBottom: false)
        #expect(!state.followsTail)
    }

    @Test func reachingBottomResumesFollowing() {
        var state = ChatTranscriptFollowState()
        state.userBeganScrolling()
        state.userEndedScrolling(atBottom: true)
        #expect(state.followsTail)
    }

    @Test func reloadReturnsReaderToTheirMessage() {
        var state = ChatTranscriptFollowState()
        state.userBeganScrolling()
        state.userEndedScrolling(atBottom: false)
        state.transcriptCleared(visibleRowID: "m4")
        #expect(state.takeReadingAnchor(availableRowIDs: ["m3", "m4", "m5"]) == "m4")
        #expect(state.takeReadingAnchor(availableRowIDs: ["m4"]) == nil)
    }

    @Test func missingReadingAnchorIsDropped() {
        var state = ChatTranscriptFollowState()
        state.userBeganScrolling()
        state.userEndedScrolling(atBottom: false)
        state.transcriptCleared(visibleRowID: "old")
        #expect(state.takeReadingAnchor(availableRowIDs: ["m1"]) == nil)
    }

    @Test func pillResumesFollowing() {
        var state = ChatTranscriptFollowState()
        state.userJumpedToTop()
        #expect(!state.followsTail)
        state.didScrollToBottom()
        #expect(state.followsTail)
    }
}
