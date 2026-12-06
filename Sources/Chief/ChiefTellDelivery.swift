import AppKit
import CMUXAgentLaunch
import CmuxChief
import Foundation

/// Prompts agents reported submitting, by terminal surface, from their
/// `UserPromptSubmit` hooks (Claude Code and Codex both send one through
/// `feed.push`). `fleet chief tell` waits on this to know its message was
/// really submitted rather than left in the input box.
final class ChiefPromptSubmitLog: @unchecked Sendable {
    static let shared = ChiefPromptSubmitLog()

    private struct Record {
        let surfaceId: String
        let prompt: String
        let date: Date
    }

    private let lock = NSLock()
    private var records: [Record] = []
    private static let keep: TimeInterval = 300
    private static let maximumRecords = 64

    /// Called from `feed.push` for every event; keeps prompt submissions only.
    func record(_ event: WorkstreamEvent) {
        guard event.hookEventName == .userPromptSubmit,
              let surfaceId = event.surfaceId, !surfaceId.isEmpty,
              let data = event.toolInputJSON?.data(using: .utf8),
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let prompt = input["prompt"] as? String else { return }
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        records.removeAll { now.timeIntervalSince($0.date) > Self.keep }
        records.append(Record(surfaceId: surfaceId.uppercased(), prompt: prompt, date: now))
        if records.count > Self.maximumRecords { records.removeFirst(records.count - Self.maximumRecords) }
    }

    /// Whether the agent on `surfaceId` submitted `text` at or after `since`.
    func didSubmit(_ text: String, surfaceId: UUID, since: Date) -> Bool {
        let surface = surfaceId.uuidString.uppercased()
        lock.lock()
        defer { lock.unlock() }
        return records.contains { record in
            record.surfaceId == surface && record.date >= since && ChiefTellProbe.promptMatches(record.prompt, sent: text)
        }
    }
}

extension TerminalController {
    /// How `fleet chief tell` reports a delivery.
    enum ChiefTellStatus: String {
        /// The agent's prompt-submit hook reported this message.
        case submitted
        /// The input box is empty again but no submit was reported yet: the
        /// agent is busy and queued it (or its hooks are off).
        case queued
        /// The message is still in the input box after every Enter.
        case pending
        /// `enter: false`: typed without submitting.
        case typed
    }

    /// `chief.tell`: puts a message into the agent of a workspace Chief started
    /// and submits it, reporting honestly whether that worked.
    ///
    /// The text goes in as one bracketed paste, so newlines inside it stay
    /// newlines. Enter follows as its own key event after a pause: a "\r" sent
    /// with the text is either part of the paste or races it. Then it waits for the agent's
    /// prompt-submit hook; without one, it reads the input box, presses Enter
    /// again while the text is still there, and says what it found.
    nonisolated func v2ChiefTell(params: [String: Any]) async -> V2CallResult {
        guard let handle = v2RawString(params, "workspace"),
              let text = v2RawString(params, "text"), !text.isEmpty else {
            return .err(code: "invalid_params", message: "workspace and text are required", data: nil)
        }
        let submit = v2Bool(params, "enter") ?? true

        enum Target: Sendable {
            case ok(workspaceId: UUID, panelId: UUID)
            case noWorkspace, notStartedByChief, noTerminal
        }
        let target: Target = await MainActor.run {
            guard let (workspace, _) = ChiefFleetSnapshot.resolveWorkspace(handle) else { return .noWorkspace }
            guard ChiefService.shared.isStartedByChief(workspace.id) else { return .notStartedByChief }
            // The agent's terminal: a panel with an agent state, else the focused one.
            let agentPanel = workspace.agentLifecycleStatesByPanelId.keys.first { workspace.panels[$0] is TerminalPanel }
            guard let panelId = agentPanel ?? workspace.focusedPanelId, workspace.panels[panelId] is TerminalPanel else {
                return .noTerminal
            }
            return .ok(workspaceId: workspace.id, panelId: panelId)
        }
        let workspaceId: UUID
        let panelId: UUID
        switch target {
        case let .ok(workspace, panel):
            workspaceId = workspace
            panelId = panel
        case .noWorkspace:
            return .err(code: "not_found", message: "No workspace matches \(handle)", data: nil)
        case .notStartedByChief:
            return .err(
                code: "not_started_by_chief",
                message: "Chief did not start this workspace. Ask the user; with their OK use `fleet send --workspace \(handle)` (it shows an approval card).",
                data: nil
            )
        case .noTerminal:
            return .err(code: "not_found", message: "The workspace has no terminal", data: nil)
        }
        let workspaceRef = v2Ref(kind: .workspace, uuid: workspaceId)

        let started = Date()
        let typed: Bool = await MainActor.run {
            // Ghostty's paste path: bracketed when the agent turned bracketed
            // paste on (Claude Code and Codex do), so newlines stay text. Typed
            // input would turn each newline into Enter and submit line one alone.
            Self.chiefTellPanel(workspaceId: workspaceId, panelId: panelId)?.sendText(text) ?? false
        }
        func result(_ status: ChiefTellStatus, attempts: Int, detail: String) -> V2CallResult {
            .ok([
                "workspace_id": workspaceId.uuidString,
                "workspace_ref": workspaceRef,
                "surface_id": panelId.uuidString,
                "status": status.rawValue,
                "submitted": status == .submitted,
                "enter_attempts": attempts,
                "detail": detail,
            ])
        }
        guard typed else {
            return .err(code: "unavailable", message: "The agent's terminal did not accept input", data: nil)
        }
        await MainActor.run {
            ChiefService.shared.noteTold(workspaceID: workspaceId.uuidString, text: text)
        }
        guard submit else {
            return result(.typed, attempts: 0, detail: "Typed into the input box without pressing Enter.")
        }

        // Let the paste land before Enter, or Enter can arrive inside it.
        try? await Task.sleep(nanoseconds: 180_000_000)
        let maximumAttempts = 2
        for attempt in 1...maximumAttempts {
            _ = await MainActor.run {
                Self.chiefTellPanel(workspaceId: workspaceId, panelId: panelId)?.sendNamedKey("enter")
            }
            // The hook arrives within a second when the agent is idle.
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if ChiefPromptSubmitLog.shared.didSubmit(text, surfaceId: panelId, since: started) {
                    return result(.submitted, attempts: attempt, detail: "The agent reported the prompt as submitted.")
                }
            }
            let screen = chiefTellScreen(workspaceId: workspaceId, panelId: panelId)
            if let screen, !ChiefTellProbe.inputStillHolds(text, screen: screen) {
                return result(
                    .queued,
                    attempts: attempt,
                    detail: "The input box is empty again but the agent has not reported the prompt yet; it is likely busy and queued it."
                )
            }
            if attempt < maximumAttempts {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        if ChiefPromptSubmitLog.shared.didSubmit(text, surfaceId: panelId, since: started) {
            return result(.submitted, attempts: maximumAttempts, detail: "The agent reported the prompt as submitted.")
        }
        return result(
            .pending,
            attempts: maximumAttempts,
            detail: "The message is still in the agent's input box after pressing Enter twice. Its focus may be outside the input (for example on the subagent list); the user can press Enter there."
        )
    }

    @MainActor
    private static func chiefTellPanel(workspaceId: UUID, panelId: UUID) -> TerminalPanel? {
        guard let (workspace, _) = ChiefFleetSnapshot.workspace(id: workspaceId) else { return nil }
        return workspace.panels[panelId] as? TerminalPanel
    }

    /// The bottom of the agent's terminal as plain text.
    private nonisolated func chiefTellScreen(workspaceId: UUID, panelId: UUID) -> String? {
        let read = v2SurfaceReadText(params: [
            "workspace_id": workspaceId.uuidString,
            "surface_id": panelId.uuidString,
            "lines": 30,
        ])
        guard case let .ok(value) = read, let payload = value as? [String: Any] else { return nil }
        return payload["text"] as? String
    }
}
