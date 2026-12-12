import Foundation

/// The whole visible state of Chief's chat, returned by `mobile.chief.snapshot`.
///
/// The phone replaces its transcript with a snapshot, then folds
/// ``ChiefMobileChange`` events on top of it (see ``ChiefMobileTranscript``).
public struct ChiefMobileSnapshot: Codable, Sendable, Equatable {
    /// The Mac's change counter at the time of the snapshot. Changes with a
    /// revision at or below it are already contained in this snapshot.
    public var revision: Int
    /// Whether Chief is working on a turn.
    public var isRunning: Bool
    /// The reply Chief is writing right now (empty between replies).
    public var draft: String
    /// The newest rows, oldest first.
    public var entries: [ChiefMobileEntry]
    /// Whether the Mac holds older rows than ``entries`` starts with.
    public var hasEarlier: Bool

    /// Creates a snapshot.
    ///
    /// - Parameters:
    ///   - revision: The Mac's change counter.
    ///   - isRunning: Whether a turn is running.
    ///   - draft: The in-progress reply.
    ///   - entries: The newest rows, oldest first.
    ///   - hasEarlier: Whether older rows were left out.
    public init(revision: Int, isRunning: Bool, draft: String, entries: [ChiefMobileEntry], hasEarlier: Bool) {
        self.revision = revision
        self.isRunning = isRunning
        self.draft = draft
        self.entries = entries
        self.hasEarlier = hasEarlier
    }

    enum CodingKeys: String, CodingKey {
        case revision
        case isRunning = "is_running"
        case draft
        case entries
        case hasEarlier = "has_earlier"
    }
}
