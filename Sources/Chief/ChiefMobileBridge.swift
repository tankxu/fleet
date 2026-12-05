import CMUXMobileCore
import Combine
import Foundation

/// Mirrors Chief's chat to paired phones over the mobile RPC.
///
/// Answers `mobile.chief.snapshot` and pushes a ``ChiefMobileChange`` on the
/// `chief.changed` topic whenever the rows, the running flag or the
/// streaming draft change. Changes are coalesced (``flushDelay``) so a
/// streaming reply costs a few events a second, not one per token.
///
/// Started lazily by the first `mobile.chief.*` call: a phone always pulls a
/// snapshot before it relies on events, so nothing is lost before that.
@MainActor
final class ChiefMobileBridge {
    static let shared = ChiefMobileBridge()

    /// Coalescing window for pushes while Chief streams a reply.
    private static let flushDelay: Duration = .milliseconds(150)
    /// Longest row text sent to the phone; longer text is cut with an ellipsis.
    private static let maximumTextLength = 16_000
    private static let maximumDetailLength = 4_000

    private let service: ChiefService
    private let wire = ChiefMobileWire()
    private var revision = 0
    private var sentEntries: [ChiefMobileEntry] = []
    private var sentIsRunning = false
    private var sentDraft = ""
    private var flushTask: Task<Void, Never>?
    /// `ChiefService` is an existing `ObservableObject`; `objectWillChange` is
    /// the only change signal it offers without editing it, so this one
    /// Combine subscription is the seam. It only schedules a flush.
    private var changeSubscription: AnyCancellable?

    init(service: ChiefService = .shared) {
        self.service = service
    }

    /// Begins observing Chief. Idempotent.
    func start() {
        guard changeSubscription == nil else { return }
        captureCurrentState()
        changeSubscription = service.objectWillChange.sink { [weak self] _ in
            // ChiefService is @MainActor, so its mutations (and this signal) run on main.
            MainActor.assumeIsolated { self?.scheduleFlush() }
        }
    }

    /// The current chat, after pushing any pending change so the snapshot's
    /// revision covers everything the phone may have been sent.
    ///
    /// - Parameter limit: The most rows to include (newest kept).
    func snapshot(limit: Int) -> ChiefMobileSnapshot {
        start()
        flush()
        let rows = sentEntries
        let kept = Array(rows.suffix(max(1, limit)))
        return ChiefMobileSnapshot(
            revision: revision,
            isRunning: sentIsRunning,
            draft: sentDraft,
            entries: kept,
            hasEarlier: kept.count < rows.count
        )
    }

    /// The snapshot as a JSON object for an RPC result.
    func snapshotPayload(limit: Int) throws -> Any {
        try wire.jsonObject(snapshot(limit: limit))
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            // A genuine coalescing window, not a settle-wait: objectWillChange
            // fires before the mutation lands, and draft deltas arrive per token.
            try? await Task.sleep(for: Self.flushDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        let entries = service.entries.map(Self.mobileEntry)
        let isRunning = service.isRunning
        let draft = service.draft
        guard entries != sentEntries || isRunning != sentIsRunning || draft != sentDraft else { return }
        revision += 1
        let change = ChiefMobileChange.between(
            previous: sentEntries,
            current: entries,
            revision: revision,
            isRunning: isRunning,
            draft: draft
        )
        sentEntries = entries
        sentIsRunning = isRunning
        sentDraft = draft
        guard MobileHostService.hasEventSubscribers(topic: ChiefMobileWire.changedTopic),
              let payload = try? wire.jsonObject(change) as? [String: Any] else { return }
        MobileHostService.emitEvent(topic: ChiefMobileWire.changedTopic, payload: payload)
    }

    private func captureCurrentState() {
        sentEntries = service.entries.map(Self.mobileEntry)
        sentIsRunning = service.isRunning
        sentDraft = service.draft
    }

    static func mobileEntry(_ entry: ChiefEntry) -> ChiefMobileEntry {
        ChiefMobileEntry(
            id: entry.id.uuidString,
            kind: entry.kind.rawValue,
            date: entry.date,
            text: clipped(entry.text, to: maximumTextLength),
            detail: entry.detail.map { clipped($0, to: maximumDetailLength) },
            status: entry.status,
            options: entry.options,
            workspaceID: entry.workspaceID,
            choice: recordedChoice(of: entry)
        )
    }

    /// The choice-button option recorded on the row, read by label so this
    /// file needs no change once `ChiefEntry` gains its `choice` field.
    private static func recordedChoice(of entry: ChiefEntry) -> String? {
        Mirror(reflecting: entry).children.first { $0.label == "choice" }?.value as? String
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}
