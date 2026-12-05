#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileSupport
import Foundation
import Observation

/// The Chief tab's state: the phone's copy of Chief's chat plus the actions
/// the user can take on it.
///
/// ``run(source:)`` binds the model to one connection: it subscribes to
/// `chief.changed`, pulls a snapshot, and folds changes until the connection
/// drops. Any change the transcript cannot apply triggers another snapshot,
/// so a missed event heals itself.
@MainActor
@Observable
final class ChiefChatModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed
    }

    private(set) var transcript = ChiefMobileTranscript()
    private(set) var phase: Phase = .loading
    /// A short, localized reason the last action failed; cleared by the next one.
    private(set) var actionError: String?
    private(set) var isSending = false
    /// Approval rows with an answer in flight.
    private(set) var answeringEntryIDs: Set<String> = []
    /// Replies whose choice button the user tapped here (hides the buttons at once).
    private(set) var chosenEntryIDs: Set<String> = []

    @ObservationIgnored private var source: MobileChiefSource?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var refreshAgain = false

    /// Follows Chief over `source` until its change stream ends.
    func run(source: MobileChiefSource) async {
        self.source = source
        if !transcript.isLoaded { phase = .loading }
        let changes = await source.changes()
        let loader = Task { await self.refresh() }
        defer { loader.cancel() }
        for await change in changes {
            if transcript.apply(change) == .needsSnapshot {
                requestRefresh()
            }
        }
    }

    /// Drops the connection binding (the Mac went away or lost Chief support).
    func detach() {
        source = nil
    }

    /// Pulls a fresh snapshot (also used by pull-to-refresh and Try Again).
    func refresh() async {
        guard let source else { return }
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            do {
                let snapshot = try await source.snapshot()
                transcript.apply(snapshot)
                phase = .ready
            } catch {
                if !transcript.isLoaded { phase = .failed }
            }
        } while refreshAgain && !Task.isCancelled
    }

    /// Sends `text` to Chief. Returns whether the Mac accepted it, so the
    /// composer can keep the text on failure.
    @discardableResult
    func send(_ text: String, choiceEntryID: String? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let source else { return false }
        actionError = nil
        isSending = true
        defer { isSending = false }
        do {
            try await source.send(trimmed, choiceEntryID: choiceEntryID)
            return true
        } catch {
            actionError = L10n.string("mobile.chief.error.send", defaultValue: "Couldn't send the message to Chief.")
            return false
        }
    }

    /// Sends a reply's choice-button option as the user's next message.
    func choose(_ option: String, entryID: String) async {
        chosenEntryIDs.insert(entryID)
        if !(await send(option, choiceEntryID: entryID)) {
            chosenEntryIDs.remove(entryID)
        }
    }

    /// Answers an approval card.
    func answer(entryID: String, choice: String) async {
        guard let source, !answeringEntryIDs.contains(entryID) else { return }
        actionError = nil
        answeringEntryIDs.insert(entryID)
        defer { answeringEntryIDs.remove(entryID) }
        do {
            try await source.answer(entryID: entryID, choice: choice)
        } catch {
            actionError = L10n.string(
                "mobile.chief.error.answer",
                defaultValue: "Couldn't answer. The request may have expired."
            )
            requestRefresh()
        }
    }

    /// Stops Chief's running turn.
    func stop() async {
        guard let source else { return }
        actionError = nil
        do {
            try await source.stop()
        } catch {
            actionError = L10n.string("mobile.chief.error.stop", defaultValue: "Couldn't stop Chief.")
        }
    }

    /// The choice buttons to show under the last reply, if any.
    var visibleChoices: (entryID: String, options: [String])? {
        guard let choices = transcript.activeChoices, !chosenEntryIDs.contains(choices.entryID) else { return nil }
        return choices
    }

    private func requestRefresh() {
        if isRefreshing {
            refreshAgain = true
        } else {
            Task { await refresh() }
        }
    }
}
#endif
