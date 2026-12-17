/// Whether the transcript should stay pinned to its newest message, decided
/// by what the user did rather than by where the list happens to be.
///
/// A reconnect (for example after returning from another app) clears the
/// transcript and reloads it. While it is empty the list sits at the top, so
/// "is it at the bottom right now" stops saying what the user wanted. This
/// keeps the intent across that gap: only the user's own scrolling turns
/// following off, and reaching the bottom (or the scroll-to-bottom pill)
/// turns it back on.
///
/// For a user who was reading older messages, it also remembers the message
/// at the top of the screen across the reload, so the list can return there.
struct ChatTranscriptFollowState: Equatable {
    /// Keep the newest message in view as the transcript changes.
    private(set) var followsTail = true
    /// The row id the user was reading when the transcript was cleared.
    private(set) var readingAnchorID: String?

    /// The user started dragging the list: they own the position now.
    mutating func userBeganScrolling() {
        followsTail = false
    }

    /// The user's scroll came to rest.
    mutating func userEndedScrolling(atBottom: Bool) {
        followsTail = atBottom
    }

    /// The user tapped the status bar to jump to the top.
    mutating func userJumpedToTop() {
        followsTail = false
    }

    /// A programmatic scroll to the newest message (pill, send, first load).
    mutating func didScrollToBottom() {
        followsTail = true
    }

    /// The transcript lost all its rows (reload after a reconnect).
    /// `visibleRowID` is the message at the top of the screen just before.
    mutating func transcriptCleared(visibleRowID: String?) {
        guard !followsTail, let visibleRowID else { return }
        readingAnchorID = visibleRowID
    }

    /// Rows are back: returns the saved reading position if the reloaded rows
    /// still contain it, and forgets it either way.
    mutating func takeReadingAnchor(availableRowIDs: Set<String>) -> String? {
        defer { readingAnchorID = nil }
        guard let readingAnchorID, availableRowIDs.contains(readingAnchorID) else { return nil }
        return readingAnchorID
    }
}
