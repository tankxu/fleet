import Foundation

/// One `chief.changed` event: how Chief's chat moved since the previous event.
///
/// Rows are sent as a suffix: every row after ``afterID`` is replaced by
/// ``entries``. That one shape covers appended rows, status updates on recent
/// rows (a tool finishing, an approval answered) and a removed last row. When
/// the suffix would be too long (a cleared chat with a long new history,
/// rows trimmed at the front), the Mac sets ``resync`` and the phone pulls a
/// fresh ``ChiefMobileSnapshot`` instead.
public struct ChiefMobileChange: Codable, Sendable, Equatable {
    /// The Mac's change counter after this change; strictly increasing.
    public var revision: Int
    /// Whether Chief is working on a turn.
    public var isRunning: Bool
    /// The reply Chief is writing right now.
    public var draft: String
    /// The id of the last unchanged row, or `nil` when every row changed
    /// (``entries`` then is the whole transcript, possibly empty).
    public var afterID: String?
    /// The rows that follow ``afterID``, oldest first.
    public var entries: [ChiefMobileEntry]
    /// The change could not be expressed as a suffix; pull a snapshot.
    public var resync: Bool

    /// Creates a change.
    ///
    /// - Parameters:
    ///   - revision: The Mac's change counter after this change.
    ///   - isRunning: Whether a turn is running.
    ///   - draft: The in-progress reply.
    ///   - afterID: The last unchanged row's id, or `nil` to replace every row.
    ///   - entries: The rows after `afterID`.
    ///   - resync: Whether the phone must pull a snapshot instead.
    public init(
        revision: Int,
        isRunning: Bool,
        draft: String,
        afterID: String?,
        entries: [ChiefMobileEntry],
        resync: Bool = false
    ) {
        self.revision = revision
        self.isRunning = isRunning
        self.draft = draft
        self.afterID = afterID
        self.entries = entries
        self.resync = resync
    }

    /// Builds the change that turns `previous` rows into `current` rows.
    ///
    /// The suffix starts at the first row that differs. When no row is shared
    /// the change replaces the whole transcript, and when more than
    /// `maximumSuffix` rows would be sent it becomes a resync marker without
    /// rows.
    ///
    /// ```swift
    /// let change = ChiefMobileChange.between(
    ///     previous: lastSent, current: rows,
    ///     revision: revision, isRunning: false, draft: ""
    /// )
    /// ```
    ///
    /// - Parameters:
    ///   - previous: The rows the last change described.
    ///   - current: The rows now.
    ///   - revision: The new change counter.
    ///   - isRunning: Whether a turn is running.
    ///   - draft: The in-progress reply.
    ///   - maximumSuffix: The longest run of rows sent inline.
    /// - Returns: The change to emit.
    public static func between(
        previous: [ChiefMobileEntry],
        current: [ChiefMobileEntry],
        revision: Int,
        isRunning: Bool,
        draft: String,
        maximumSuffix: Int = 40
    ) -> ChiefMobileChange {
        var common = 0
        let limit = min(previous.count, current.count)
        while common < limit, previous[common] == current[common] {
            common += 1
        }
        let suffix = Array(current[common...])
        guard suffix.count <= maximumSuffix else {
            return ChiefMobileChange(
                revision: revision, isRunning: isRunning, draft: draft, afterID: nil, entries: [], resync: true
            )
        }
        return ChiefMobileChange(
            revision: revision,
            isRunning: isRunning,
            draft: draft,
            afterID: common == 0 ? nil : current[common - 1].id,
            entries: suffix
        )
    }

    enum CodingKeys: String, CodingKey {
        case revision
        case isRunning = "is_running"
        case draft
        case afterID = "after_id"
        case entries
        case resync
    }
}
