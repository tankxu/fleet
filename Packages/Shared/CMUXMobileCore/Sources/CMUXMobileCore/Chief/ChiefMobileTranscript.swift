import Foundation

/// The phone's copy of Chief's chat: a snapshot with changes folded on top.
///
/// Pure value state, so the merge rules are testable without a connection:
///
/// ```swift
/// var transcript = ChiefMobileTranscript()
/// transcript.apply(snapshot)
/// if transcript.apply(change) == .needsSnapshot { /* pull mobile.chief.snapshot */ }
/// ```
public struct ChiefMobileTranscript: Sendable, Equatable {
    /// What folding one change did.
    public enum Outcome: Sendable, Equatable {
        /// The change was applied.
        case applied
        /// The change is not newer than the state already held; nothing
        /// changed. Pull a snapshot anyway: a Mac that relaunched counts its
        /// revisions from zero again, and the next snapshot is taken whatever
        /// its revision.
        case stale
        /// The change cannot be applied to this state; pull a snapshot.
        case needsSnapshot
    }

    /// The rows, oldest first.
    public private(set) var entries: [ChiefMobileEntry] = []
    /// Whether Chief is working on a turn.
    public private(set) var isRunning = false
    /// The reply Chief is writing right now.
    public private(set) var draft = ""
    /// Whether older rows exist on the Mac.
    public private(set) var hasEarlier = false
    /// The Mac revision this state reflects, or `nil` before the first snapshot.
    public private(set) var revision: Int?
    /// Set by a stale change: the next snapshot replaces the state even if its
    /// revision is lower (the Mac relaunched and counts from zero again).
    private var acceptsAnySnapshot = false

    /// Creates an empty transcript that has not loaded yet.
    public init() {}

    /// Whether a snapshot has been applied.
    public var isLoaded: Bool { revision != nil }

    /// Replaces the state with a snapshot, unless the state is already newer.
    ///
    /// - Parameter snapshot: The snapshot the Mac returned.
    public mutating func apply(_ snapshot: ChiefMobileSnapshot) {
        if let revision, revision > snapshot.revision, !acceptsAnySnapshot { return }
        acceptsAnySnapshot = false
        entries = snapshot.entries
        isRunning = snapshot.isRunning
        draft = snapshot.draft
        hasEarlier = snapshot.hasEarlier
        revision = snapshot.revision
    }

    /// Folds one change event into the state.
    ///
    /// - Parameter change: The `chief.changed` payload.
    /// - Returns: Whether the change applied, was stale, or needs a snapshot.
    @discardableResult
    public mutating func apply(_ change: ChiefMobileChange) -> Outcome {
        guard let revision else { return .needsSnapshot }
        guard change.revision > revision else {
            acceptsAnySnapshot = true
            return .stale
        }
        if change.resync { return .needsSnapshot }
        if let afterID = change.afterID {
            guard let index = entries.lastIndex(where: { $0.id == afterID }) else { return .needsSnapshot }
            entries = Array(entries[...index]) + change.entries
        } else {
            entries = change.entries
            hasEarlier = false
        }
        isRunning = change.isRunning
        draft = change.draft
        self.revision = change.revision
        return .applied
    }

    /// The reply whose choice buttons are live: the last row when it is a
    /// Chief reply carrying a `choices` block and nothing was picked yet.
    ///
    /// Once the user (on any device) sends a message, the reply is no longer
    /// last and its buttons go away.
    public var activeChoices: (entryID: String, options: [String])? {
        guard !isRunning, let last = entries.last, last.knownKind == .chief, last.choice == nil else { return nil }
        let options = ChiefMobileChoices(text: last.text).options
        return options.isEmpty ? nil : (last.id, options)
    }
}
