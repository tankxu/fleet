import Foundation

/// One line of the twin list: plain values only, safe below a SwiftUI `ForEach`.
public struct TwinListRow: Sendable, Equatable, Identifiable {
    /// The twin.
    public var entry: TwinRegistryEntry
    /// Whether `/v1/health` answers.
    public var healthResponding: Bool?
    /// Whether launchd has the label loaded.
    public var launchdLoaded: Bool?
    /// Channel → ready (only with the owner token).
    public var channels: [String: Bool]
    /// Busy slots.
    public var slotsBusy: Int
    /// All slots.
    public var slotsTotal: Int
    /// Isolated slots.
    public var slotsIsolated: Int
    /// The newest task.
    public var latestTask: TwinTaskSummary?
    /// Why some of the above is unknown.
    public var issue: TwinAdminIssue?
    /// Still loading.
    public var isLoading: Bool

    public var id: String { entry.id }

    /// A row with nothing known yet.
    public init(entry: TwinRegistryEntry) {
        self.entry = entry
        channels = [:]
        slotsBusy = 0
        slotsTotal = 0
        slotsIsolated = 0
        isLoading = true
    }
}
