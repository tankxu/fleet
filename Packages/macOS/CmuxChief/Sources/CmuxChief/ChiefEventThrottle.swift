public import Foundation

/// Decides which agent events become rows in Chief's chat, so reporting every
/// workspace's agents does not flood it.
///
/// An event is dropped (it still reaches Chief's model as context) when:
/// - the same workspace reported the same kind with the same text within
///   ``duplicateWindow`` (a re-sent hook, a resumed idle agent);
/// - the same workspace reported the same kind within ``perWorkspaceInterval``;
/// - ``globalLimit`` rows were already shown within ``globalWindow``.
public struct ChiefEventThrottle: Sendable {
    public static let duplicateWindow: TimeInterval = 10 * 60
    public static let perWorkspaceInterval: TimeInterval = 20
    public static let globalWindow: TimeInterval = 2 * 60
    public static let globalLimit = 8

    private struct Shown: Sendable {
        let workspaceID: String
        let kind: String
        let text: String
        let date: Date
    }

    private var shown: [Shown] = []

    public init() {}

    /// Whether to show this event as a chat row; records it when it does.
    public mutating func admit(workspaceID: String, kind: String, text: String, now: Date = Date()) -> Bool {
        shown.removeAll { now.timeIntervalSince($0.date) > Self.duplicateWindow }
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let sameKind = shown.filter { $0.workspaceID == workspaceID && $0.kind == kind }
        if sameKind.contains(where: { $0.text == normalized }) { return false }
        if sameKind.contains(where: { now.timeIntervalSince($0.date) < Self.perWorkspaceInterval }) { return false }
        let recent = shown.filter { now.timeIntervalSince($0.date) < Self.globalWindow }
        if recent.count >= Self.globalLimit { return false }
        shown.append(Shown(workspaceID: workspaceID, kind: kind, text: normalized, date: now))
        return true
    }
}
