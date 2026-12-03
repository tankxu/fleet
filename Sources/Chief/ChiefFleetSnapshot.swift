import AppKit
import CmuxChief
import Foundation

/// Builds Chief's view of the app: every open workspace with its agents, and
/// the project folders `fleet chief dispatch --project` resolves.
///
/// Everything comes from records the app already keeps: the per-panel agent
/// lifecycle, the live agent index (session ids), the agent hooks' session
/// store (each session's last message) and the notification store. Nothing
/// here reads a terminal or runs a model.
@MainActor
enum ChiefFleetSnapshot {
    /// Every main window's tab manager, the key window's first.
    static func tabManagers() -> [TabManager] {
        guard let app = AppDelegate.shared else { return [] }
        var managers = app.allMainWindowTabManagersForDebug()
        if let key = app.activeTabManagerForCommands(),
           let index = managers.firstIndex(where: { $0 === key }) {
            managers.insert(managers.remove(at: index), at: 0)
        }
        return managers
    }

    /// The workspace with `id` and the tab manager that owns it.
    static func workspace(id: UUID) -> (Workspace, TabManager)? {
        for manager in tabManagers() {
            if let workspace = manager.tabs.first(where: { $0.id == id }) { return (workspace, manager) }
        }
        return nil
    }

    /// Resolves a workspace handle the way Chief writes it: a ref
    /// (`workspace:3`), a UUID, or an exact or unique-prefix title.
    static func resolveWorkspace(_ handle: String) -> (Workspace, TabManager)? {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed) { return workspace(id: uuid) }
        let all = tabManagers().flatMap { manager in manager.tabs.map { ($0, manager) } }
        let refs = TerminalController.shared.v2WorkspaceRefs(for: all.map(\.0.id))
        if let match = all.first(where: { refs[$0.0.id] == trimmed }) { return match }
        let lower = trimmed.lowercased()
        if let exact = all.first(where: { $0.0.title.lowercased() == lower }) { return exact }
        let prefixed = all.filter { $0.0.title.lowercased().hasPrefix(lower) }
        return prefixed.count == 1 ? prefixed[0] : nil
    }

    /// The `<fleet-state>` workspaces.
    static func workspaces(startedByChief: Set<String>) -> [FleetChiefState.Workspace] {
        let hookMessages = ChiefHookSessionMessages.shared.lastMessages()
        var result: [FleetChiefState.Workspace] = []
        let managers = tabManagers()
        let allIDs = managers.flatMap { $0.tabs.map(\.id) }
        let refs = TerminalController.shared.v2WorkspaceRefs(for: allIDs)
        for manager in managers {
            for workspace in manager.tabs {
                result.append(FleetChiefState.Workspace(
                    ref: refs[workspace.id] ?? workspace.id.uuidString,
                    id: workspace.id.uuidString,
                    title: workspace.title,
                    directory: workspace.resolvedWorkingDirectory() ?? workspace.currentDirectory,
                    isSelected: manager.selectedTabId == workspace.id,
                    startedByChief: startedByChief.contains(workspace.id.uuidString),
                    agents: agents(in: workspace, hookMessages: hookMessages)
                ))
            }
        }
        return result
    }

    /// The agents in one workspace, one per panel and lifecycle key.
    static func agents(in workspace: Workspace, hookMessages: [String: String]) -> [FleetChiefState.Agent] {
        var agents: [FleetChiefState.Agent] = []
        let notificationText = TerminalNotificationStore.shared.latestNotification(forTabId: workspace.id)
            .map { [$0.subtitle, $0.body].filter { !$0.isEmpty }.joined(separator: " — ") }
        for (panelID, states) in workspace.agentLifecycleStatesByPanelId.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            for (key, state) in states.sorted(by: { $0.key < $1.key }) where !AgentHibernationLifecycleStatusKeys.isManualKey(key) {
                let session = SharedLiveAgentIndex.shared.snapshot(workspaceId: workspace.id, panelId: panelID)?.sessionId
                let message = session.flatMap { hookMessages[$0] } ?? notificationText
                agents.append(FleetChiefState.Agent(
                    kind: displayKind(key),
                    state: stateName(state),
                    sessionID: session,
                    lastMessage: message
                ))
            }
        }
        // An agent that started but has not reported a state yet (no prompt so far).
        for panelID in workspace.panels.keys.sorted(by: { $0.uuidString < $1.uuidString })
        where workspace.agentLifecycleStatesByPanelId[panelID] == nil {
            guard let snapshot = SharedLiveAgentIndex.shared.snapshot(workspaceId: workspace.id, panelId: panelID) else { continue }
            agents.append(FleetChiefState.Agent(
                kind: String(describing: snapshot.kind),
                state: "idle",
                sessionID: snapshot.sessionId,
                lastMessage: hookMessages[snapshot.sessionId]
            ))
        }
        return agents
    }

    static func displayKind(_ key: String) -> String {
        key == "claude_code" ? "claude" : key
    }

    static func stateName(_ state: AgentHibernationLifecycleState) -> String {
        switch state {
        case .running: return "working"
        case .needsInput: return "needs-input"
        case .idle: return "idle"
        case .unknown: return "unknown"
        }
    }

    // MARK: Projects

    /// Subfolders of the configured roots, by name. Hidden folders and
    /// files are skipped; a root that is itself missing contributes nothing.
    nonisolated static func projects(roots: [String]) -> [FleetChiefProject] {
        var seen = Set<String>()
        var projects: [FleetChiefProject] = []
        let files = FileManager.default
        for root in roots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
            guard let names = try? files.contentsOfDirectory(atPath: rootURL.path) else { continue }
            for name in names.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
            where !name.hasPrefix(".") {
                let url = rootURL.appendingPathComponent(name, isDirectory: true)
                var isDirectory: ObjCBool = false
                guard files.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                      seen.insert(url.path).inserted else { continue }
                projects.append(FleetChiefProject(name: name, path: url.path))
            }
        }
        return projects
    }

    /// The project `name` names: an exact name, else a unique prefix, else a
    /// unique substring, case-insensitive. Returns the candidates when ambiguous.
    nonisolated static func resolveProject(_ name: String, in projects: [FleetChiefProject])
        -> (match: FleetChiefProject?, candidates: [FleetChiefProject]) {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return (nil, []) }
        if let exact = projects.first(where: { $0.name.lowercased() == needle }) { return (exact, [exact]) }
        let prefixed = projects.filter { $0.name.lowercased().hasPrefix(needle) }
        if prefixed.count == 1 { return (prefixed[0], prefixed) }
        if prefixed.count > 1 { return (nil, prefixed) }
        let contained = projects.filter { $0.name.lowercased().contains(needle) }
        return (contained.count == 1 ? contained[0] : nil, contained)
    }
}

/// The last message of each agent session, from the agent hooks' session
/// stores (`~/.cmuxterm/<agent>-hook-sessions.json`, `lastBody`). Re-read
/// only when a store file changes.
@MainActor
final class ChiefHookSessionMessages {
    static let shared = ChiefHookSessionMessages()

    private var cache: [URL: (modified: Date, messages: [String: String])] = [:]

    /// Session id → last message, across the Claude Code and Codex stores.
    func lastMessages() -> [String: String] {
        var merged: [String: String] = [:]
        for kind in [RestorableAgentKind.claude, .codex] {
            let url = kind.hookStoreFileURL()
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date else { continue }
            if let cached = cache[url], cached.modified == modified {
                merged.merge(cached.messages) { current, _ in current }
                continue
            }
            let messages = Self.read(url)
            cache[url] = (modified, messages)
            merged.merge(messages) { current, _ in current }
        }
        return merged
    }

    /// One store's session id → `lastBody` (else `lastSubtitle`).
    nonisolated static func read(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessions = root["sessions"] as? [String: Any] else { return [:] }
        var messages: [String: String] = [:]
        for (key, value) in sessions {
            guard let record = value as? [String: Any] else { continue }
            let id = record["sessionId"] as? String ?? key
            let body = (record["lastBody"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (record["lastSubtitle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let body { messages[id] = body }
        }
        return messages
    }
}
