import AppKit
import CmuxChief
import Foundation

/// The `chief.*` socket methods behind `fleet chief …`.
///
/// Main-actor methods (`v2ChiefMainActor`) read and change app state:
/// status, projects, started workspaces, tell, show, memory, reports.
/// `chief.sessions` and `chief.resume` scan session files, so they run on
/// the socket worker and hop to the main actor only to read or create
/// workspaces.
extension TerminalController {
    func v2ChiefMainActor(method: String, params: [String: Any]) -> V2CallResult {
        let service = ChiefService.shared
        switch method {
        case "chief.open":
            ChiefPanelController.shared.show(activate: true)
            return .ok(["open": true])

        case "chief.status":
            let workspaces = ChiefFleetSnapshot.workspaces(startedByChief: service.startedWorkspaceIDs)
            let state = FleetChiefState(workspaces: workspaces, events: [])
            return .ok([
                "text": state.render(),
                "workspaces": workspaces.map(Self.chiefWorkspaceDict),
            ])

        case "chief.projects":
            let projects = service.projects()
            if let name = v2RawString(params, "name") {
                let resolved = ChiefFleetSnapshot.resolveProject(name, in: projects)
                if let match = resolved.match {
                    return .ok(["name": match.name, "path": match.path])
                }
                let candidates = resolved.candidates.prefix(8).map(\.name)
                return .err(
                    code: "not_found",
                    message: candidates.isEmpty
                        ? "No project matches \(name). Run `fleet chief projects` for the list."
                        : "\(name) matches several projects: \(candidates.joined(separator: ", ")). Use the full name.",
                    data: ["candidates": Array(candidates)]
                )
            }
            return .ok(["projects": projects.map { ["name": $0.name, "path": $0.path] }])

        case "chief.started":
            guard let workspaceID = v2RawString(params, "workspace_id"), UUID(uuidString: workspaceID) != nil else {
                return .err(code: "invalid_params", message: "workspace_id is required", data: nil)
            }
            service.noteStarted(
                workspaceID: workspaceID,
                agent: v2RawString(params, "agent") ?? "claude",
                task: v2RawString(params, "task") ?? "",
                kind: v2RawString(params, "kind") ?? "dispatch"
            )
            return .ok(["recorded": true])

        case "chief.show":
            guard let handle = v2RawString(params, "workspace"),
                  let (workspace, _) = ChiefFleetSnapshot.resolveWorkspace(handle) else {
                return .err(code: "not_found", message: "No workspace matches that handle", data: nil)
            }
            ChiefPanelController.shared.showWorkspace(workspace.id.uuidString)
            return .ok(["workspace_id": workspace.id.uuidString, "workspace_ref": v2Ref(kind: .workspace, uuid: workspace.id)])

        case "chief.ask":
            guard let text = v2RawString(params, "text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return .err(code: "invalid_params", message: "text is required", data: nil)
            }
            service.send(text)
            if v2Bool(params, "show") ?? true { ChiefPanelController.shared.show(activate: false) }
            return .ok(["queued": true])

        case "chief.send":
            guard let text = v2RawString(params, "text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return .err(code: "invalid_params", message: "text is required", data: nil)
            }
            let workspaceID = v2RawString(params, "workspace_id").flatMap { UUID(uuidString: $0)?.uuidString }
            service.receiveReport(text, from: v2RawString(params, "from"), workspaceID: workspaceID,
                                  taskID: v2RawString(params, "task_id"))
            return .ok(["queued": true])

        case "chief.task":
            let action = v2RawString(params, "action") ?? "list"
            switch service.taskCommand(action: action, id: v2RawString(params, "id"),
                                       text: v2RawString(params, "text"), target: v2RawString(params, "target")) {
            case .success(let task):
                if action == "list" {
                    let open = service.taskBook.visibleTasks.prefix(30).map(Self.chiefTaskDict)
                    return .ok(["tasks": Array(open)])
                }
                return .ok(task.map(Self.chiefTaskDict) ?? [:])
            case .failure(let error):
                return .err(code: "invalid_params", message: error.message, data: nil)
            }

        case "chief.memory.add":
            guard let text = v2RawString(params, "text") else {
                return .err(code: "invalid_params", message: "text is required", data: nil)
            }
            do {
                let fact = try service.rememberFact(text)
                return .ok(["id": fact.id, "text": fact.text])
            } catch {
                return .err(code: "rejected", message: String(describing: error), data: nil)
            }

        case "chief.memory.list":
            return .ok(["facts": service.memory.facts().map { ["id": $0.id, "text": $0.text] }])

        case "chief.memory.forget":
            guard let id = v2RawString(params, "id") else {
                return .err(code: "invalid_params", message: "id is required", data: nil)
            }
            do {
                let fact = try service.memory.forget(id)
                return .ok(["id": fact.id])
            } catch {
                return .err(code: "not_found", message: String(describing: error), data: nil)
            }

#if DEBUG
        case "chief.debug.mobile":
            // Runs one `mobile.chief.*` RPC body from the debug socket (dogfood without a phone).
            guard let mobileMethod = v2RawString(params, "method"), mobileMethod.hasPrefix("mobile.chief.") else {
                return .err(code: "invalid_params", message: "method must be a mobile.chief.* method", data: nil)
            }
            return v2MobileChiefDispatch(method: mobileMethod, params: params["params"] as? [String: Any] ?? [:])

        case "chief.debug.snapshot":
            // Renders the Chief window into a PNG (dogfood checks without screen recording).
            guard let path = v2RawString(params, "path"),
                  let data = ChiefPanelController.shared.debugSnapshotPNG() else {
                return .err(code: "unavailable", message: "Chief window is not open", data: nil)
            }
            do {
                try data.write(to: URL(fileURLWithPath: path))
                return .ok(["path": path, "frame": NSStringFromRect(ChiefPanelController.shared.debugFrame)])
            } catch {
                return .err(code: "io_error", message: String(describing: error), data: nil)
            }

        case "chief.debug.pin":
            // Same path as the header's pin button; reports the window's resulting state.
            if let pinned = v2Bool(params, "pinned") {
                ChiefPanelController.shared.setPinned(pinned)
            }
            return .ok(ChiefPanelController.shared.debugPinState)

        case "chief.debug.note_started":
            // Lets a tagged build test `chief.tell` on a workspace without a real dispatch.
            guard let id = v2UUID(params, "workspace_id") else {
                return .err(code: "invalid_params", message: "workspace_id is required", data: nil)
            }
            service.noteStarted(workspaceID: id.uuidString, agent: "claude", task: "debug", kind: "debug")
            return .ok(["started": id.uuidString])

        case "chief.debug.hide":
            // Same path as Esc and the close button.
            ChiefPanelController.shared.hide()
            return .ok(["unread": service.unreadCount])

        case "chief.debug.choices":
            // The newest reply with choice buttons; with `index`, picks that option
            // through the same path as a button click.
            guard let entry = service.entries.last(where: { $0.kind == .chief && !ChiefChoices.parse($0.text).options.isEmpty }) else {
                return .err(code: "not_found", message: "No reply offers choices", data: nil)
            }
            let options = ChiefChoices.parse(entry.text).options
            if let index = v2Int(params, "index"), options.indices.contains(index) {
                service.choose(entryID: entry.id, option: options[index])
            }
            let current = service.entries.first { $0.id == entry.id }
            return .ok(["options": options, "choice": current?.choice ?? NSNull(), "entry_id": entry.id.uuidString])
#endif

        case "chief.memory.path":
            let paths = service.memory.paths
            return .ok([
                "directory": paths.directory.path,
                "person": paths.person.path,
                "instructions": paths.instructions.path,
                "facts": paths.facts.path,
            ])

        default:
            return .err(code: "method_not_found", message: "Unknown method", data: nil)
        }
    }


    static func chiefTaskDict(_ task: ChiefTask) -> [String: Any] {
        var dict: [String: Any] = [
            "id": task.id,
            "title": task.title,
            "status": task.status.rawValue,
            "updated": ISO8601DateFormatter().string(from: task.updatedAt),
            "workspace_ids": task.workspaceIDs,
        ]
        if let result = task.result { dict["result"] = result }
        if let mergedInto = task.mergedInto { dict["merged_into"] = mergedInto }
        return dict
    }
    private static func chiefWorkspaceDict(_ workspace: FleetChiefState.Workspace) -> [String: Any] {
        [
            "workspace_ref": workspace.ref,
            "workspace_id": workspace.id,
            "title": workspace.title,
            "cwd": workspace.directory ?? NSNull(),
            "selected": workspace.isSelected,
            "started_by_chief": workspace.startedByChief,
            "agents": workspace.agents.map { agent in
                [
                    "agent": agent.kind,
                    "state": agent.state,
                    "session_id": agent.sessionID ?? NSNull(),
                    "last_message": agent.lastMessage ?? NSNull(),
                ] as [String: Any]
            },
        ]
    }

    /// Types `text` into the agent of a workspace Chief started, then Return.
    // MARK: Worker lane

    /// `chief.sessions`: recent Claude Code and Codex sessions on disk, newest
    /// first, optionally filtered by text (title or folder) and folder.
    nonisolated func v2ChiefSessions(params: [String: Any]) async -> V2CallResult {
        let query = (params["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let cwd = (params["cwd"] as? String).map { ($0 as NSString).standardizingPath }
        let limit = min(max((params["limit"] as? Int) ?? 20, 1), 100)
        let entries = await SessionIndexStore.loadInitialEntries()
        let chiefHome = ChiefHome.resolve().root.path
        let matches = entries.filter { entry in
            // Chief's own conversations are not the user's sessions.
            if entry.cwd?.hasPrefix(chiefHome) == true { return false }
            if let cwd, !(entry.cwd.map { ($0 as NSString).standardizingPath.hasPrefix(cwd) } ?? false) { return false }
            guard !query.isEmpty else { return true }
            return entry.title.lowercased().contains(query)
                || (entry.cwd?.lowercased().contains(query) ?? false)
                || entry.sessionId.lowercased().hasPrefix(query)
        }
        let formatter = ISO8601DateFormatter()
        return .ok(["sessions": matches.prefix(limit).map { entry in
            [
                "session_id": entry.sessionId,
                "agent": entry.agent.rawValue,
                "title": ChiefDispatchTitle.title(for: entry.title, fallback: "", limit: 160),
                "cwd": entry.cwd ?? NSNull(),
                "git_branch": entry.gitBranch ?? NSNull(),
                "modified": formatter.string(from: entry.modified),
            ] as [String: Any]
        }])
    }

    /// `chief.resume`: the workspace where the session is open, or a new
    /// workspace in its folder that resumes it.
    nonisolated func v2ChiefResume(params: [String: Any]) async -> V2CallResult {
        guard let sessionID = (params["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionID.isEmpty else {
            return .err(code: "invalid_params", message: "session_id is required", data: nil)
        }
        let focus = params["focus"] as? Bool ?? false
        if let open = await MainActor.run(body: { Self.chiefOpenSession(sessionID, focus: focus) }) {
            return .ok(open)
        }
        let entries = await SessionIndexStore.loadInitialEntries()
        guard let entry = entries.first(where: { $0.sessionId == sessionID || $0.sessionId.hasPrefix(sessionID) }),
              let launch = entry.resumeLaunch else {
            return .err(
                code: "not_found",
                message: "No resumable session \(sessionID) among recent sessions. List them with `fleet chief sessions --json`.",
                data: nil
            )
        }
        // Another Fleet window or build may run it: two agents on one conversation corrupt it.
        if let pid = Self.chiefLiveSessionProcess(entry.sessionId) {
            return .err(
                code: "running_elsewhere",
                message: "Session \(entry.sessionId) is still running (pid \(pid)), outside this window. Don't resume it again; tell the user it is open in \(entry.cwd ?? "another window").",
                data: ["pid": Int(pid), "cwd": entry.cwd ?? ""]
            )
        }
        return await MainActor.run {
            Self.chiefStartResume(entry: entry, launch: launch, focus: focus)
        }
    }

    /// The pid of a live agent process on `sessionID`, if any: a running
    /// `claude`/`codex` whose arguments name the session, else one that an
    /// agent hook store (this build's or the default `~/.cmuxterm`) records.
    nonisolated static func chiefLiveSessionProcess(_ sessionID: String) -> Int32? {
        if let pid = chiefProcessNamingSession(sessionID) { return pid }
        let stores = Set([RestorableAgentKind.claude, .codex].flatMap { kind in
            [kind.hookStoreFileURL(), kind.hookStoreFileURL(environment: [:])]
        })
        for store in stores {
            guard let data = try? Data(contentsOf: store),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sessions = root["sessions"] as? [String: Any] else { continue }
            for (key, value) in sessions {
                guard let record = value as? [String: Any] else { continue }
                let id = record["sessionId"] as? String ?? key
                guard id == sessionID, let pid = record["pid"] as? Int, pid > 1 else { continue }
                if kill(pid_t(pid), 0) == 0 { return pid_t(pid) }
            }
        }
        return nil
    }

    /// A running `claude`/`codex` whose command line carries `sessionID`
    /// (`--resume <id>`, `--session-id <id>`, `resume <id>`).
    nonisolated static func chiefProcessNamingSession(_ sessionID: String) -> Int32? {
        guard sessionID.count >= 8 else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,args="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { continue }
            let words = trimmed[space...].split(separator: " ")
            guard let program = words.first.map({ URL(fileURLWithPath: String($0)).lastPathComponent }),
                  program == "claude" || program == "codex",
                  words.contains(where: { $0 == sessionID }) else { continue }
            return pid
        }
        return nil
    }

    /// The open workspace running `sessionID`, selected when `focus`.
    private static func chiefOpenSession(_ sessionID: String, focus: Bool) -> [String: Any]? {
        for manager in ChiefFleetSnapshot.tabManagers() {
            for workspace in manager.tabs {
                for panelID in workspace.panels.keys {
                    guard let snapshot = SharedLiveAgentIndex.shared.snapshot(workspaceId: workspace.id, panelId: panelID),
                          snapshot.sessionId == sessionID || snapshot.sessionId.hasPrefix(sessionID) else { continue }
                    if focus { ChiefPanelController.shared.showWorkspace(workspace.id.uuidString) }
                    ChiefService.shared.noteStarted(workspaceID: workspace.id.uuidString, agent: "claude",
                                                    task: "", kind: "resume")
                    return [
                        "status": "already_open",
                        "workspace_id": workspace.id.uuidString,
                        "workspace_ref": TerminalController.shared.v2Ref(kind: .workspace, uuid: workspace.id),
                        "surface_id": panelID.uuidString,
                        "title": workspace.title,
                    ]
                }
            }
        }
        return nil
    }

    private static func chiefStartResume(entry: SessionEntry, launch: SessionEntryResumeLaunch, focus: Bool) -> V2CallResult {
        guard let manager = ChiefFleetSnapshot.tabManagers().first else {
            return .err(code: "unavailable", message: "No Fleet window is open", data: nil)
        }
        let title = ChiefDispatchTitle.title(for: entry.title, fallback: entry.cwd.map { URL(fileURLWithPath: $0).lastPathComponent })
        let workspace = manager.addWorkspace(
            title: title,
            workingDirectory: launch.workingDirectory,
            initialTerminalInput: launch.initialInput,
            initialTerminalStartupRestoreAgent: launch.startupRestoreAgent,
            select: focus,
            eagerLoadTerminal: !focus
        )
        ChiefService.shared.noteStarted(workspaceID: workspace.id.uuidString, agent: entry.agent.rawValue,
                                        task: entry.title, kind: "resume")
        if focus { ChiefPanelController.shared.showWorkspace(workspace.id.uuidString) }
        return .ok([
            "status": "started",
            "workspace_id": workspace.id.uuidString,
            "workspace_ref": TerminalController.shared.v2Ref(kind: .workspace, uuid: workspace.id),
            "surface_id": (workspace.focusedPanelId?.uuidString as Any?) ?? NSNull(),
            "agent": entry.agent.rawValue,
            "title": title,
            "cwd": (launch.workingDirectory as Any?) ?? NSNull(),
        ])
    }
}

/// Short workspace titles from a session's first prompt.
enum ChiefDispatchTitle {
    static func title(for text: String, fallback: String?, limit: Int = 40) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let collapsed = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if collapsed.isEmpty { return fallback ?? "agent" }
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
