import Darwin
import Foundation

// `fleet chief …`: the commands Fleet's Chief (and the user) drive the app
// with. Parsing, the launcher script and the screen check live in
// `ChiefDispatchPlan.swift`; this file does the I/O.
extension CMUXCLI {
    static let chiefUsage = String(
        localized: "cli.chief.usage",
        defaultValue: """
        Usage: fleet chief <command> [options]

        Fleet's Chief: a chat that starts and watches coding agents for you.

        Commands:
          open                      Show the Chief window.
          status [--json]           Every workspace with its agents, their state and last message.
          projects [--json]         The project folders `dispatch --project` resolves.
          sessions [--query <text>] [--cwd <dir>] [--limit N] [--json]
                                    Recent Claude Code and Codex sessions on this Mac, newest first.
          dispatch [options] [-- <task>]
                                    Start one agent in a new workspace (see `fleet chief dispatch --help`).
          resume <session-id> [--focus] [--no-wait] [--json]
                                    Resume a Claude Code or Codex session in its folder, or report the
                                    workspace where it is still open.
          tell <workspace> <text>   Type text into the agent of a workspace Chief started, then press Enter.
          show <workspace>          Bring a workspace to the front.
          ask <message> [--no-show]  Send Chief a message as yourself (it answers in its window).
          send [--from <name>] [--task <id>] <text>
                                    Post a message into Chief's chat as a report (agents, scripts). From an
                                    agent Chief started, the report lands on that task's timeline.
          task list | title <id> <text> | done <id> <result> | fail <id> <result> | dismiss <id>
               | status <id> running|waiting | merge <id> <into-id> | note <id> <text>
                                    The task list: every request the user made and how it went.
          memory add <fact> | list | forget <id> | path
                                    Chief's saved facts.
        """
    )

    static let chiefDispatchUsage = String(
        localized: "cli.chief.dispatch.usage",
        defaultValue: """
        Usage: fleet chief dispatch [--project <name> | --cwd <dir>] [--agent claude|codex] [--name <title>]
                                    [--focus|--no-focus] [--no-wait] [--timeout <seconds>] [--json] [-- <task words...>]

        Start one coding agent in a new workspace. The task is handed to the agent as one argument and never
        through a shell, so quotes, $ and newlines arrive unchanged. Without a task the agent starts idle.

        Options:
          --project <name>   A project folder from `fleet chief projects` (case-insensitive, unique prefix).
          --cwd <dir>        Any folder instead; created if it does not exist yet.
          --agent            claude (default) or codex.
          --name <title>     The workspace title (default: the task's first line, else the folder name).
          --focus            Switch to the new workspace (default: it opens in the background).
          --no-wait          Don't wait for the agent to show it is working.
          --timeout <s>      How long to wait (default 45, max 600).

        status is working, ready (agent up, waiting for input), started (not checked) or failed with a
        reason: timeout, trust_prompt, sign_in or agent_not_found. A failed check exits 1.
        """
    )

    func runChiefCommand(
        _ args: [String],
        client: SocketClient,
        jsonOutput: Bool,
        windowOverride: String?
    ) throws {
        guard let subcommand = args.first?.lowercased() else {
            print(Self.chiefUsage)
            return
        }
        let rest = Array(args.dropFirst())
        switch subcommand {
        case "help", "--help", "-h":
            print(Self.chiefUsage)
        case "open":
            _ = try client.sendV2(method: "chief.open")
            if !jsonOutput { print("OK") }
        case "status":
            let payload = try client.sendV2(method: "chief.status")
            if jsonOutput {
                print(jsonString(payload))
            } else {
                print((payload["text"] as? String) ?? "")
            }
        case "projects":
            let payload = try client.sendV2(method: "chief.projects")
            if jsonOutput {
                print(jsonString(payload))
            } else {
                for project in payload["projects"] as? [[String: Any]] ?? [] {
                    print("\(project["name"] as? String ?? "")\t\(project["path"] as? String ?? "")")
                }
            }
        case "sessions":
            let (query, rem0) = parseOption(rest, name: "--query")
            let (cwd, rem1) = parseOption(rem0, name: "--cwd")
            let (limit, rem2) = parseOption(rem1, name: "--limit")
            var params: [String: Any] = [:]
            if let query = query ?? rem2.first(where: { !$0.hasPrefix("-") }) { params["query"] = query }
            if let cwd { params["cwd"] = resolvePath(cwd) }
            if let limit = limit.flatMap(Int.init) { params["limit"] = limit }
            let payload = try client.sendV2(method: "chief.sessions", params: params, responseTimeout: 40)
            if jsonOutput {
                print(jsonString(payload))
            } else {
                for session in payload["sessions"] as? [[String: Any]] ?? [] {
                    let fields = ["session_id", "modified", "cwd", "title"].map { session[$0] as? String ?? "" }
                    print(fields.joined(separator: "\t"))
                }
            }
        case "dispatch":
            try runChiefDispatchCommand(rest, client: client, jsonOutput: jsonOutput, windowOverride: windowOverride)
        case "resume":
            try runChiefResumeCommand(rest, client: client, jsonOutput: jsonOutput)
        case "tell":
            try runChiefTellCommand(rest, client: client, jsonOutput: jsonOutput)
        case "show":
            guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                throw CLIError(message: String(localized: "cli.chief.show.usage", defaultValue: "Usage: fleet chief show <workspace>"))
            }
            let payload = try client.sendV2(method: "chief.show", params: ["workspace": target])
            print(jsonOutput ? jsonString(payload) : "OK \(payload["workspace_ref"] as? String ?? target)")
        case "ask":
            let text = Self.chiefText(rest.filter { $0 != "--no-show" })
            guard !text.isEmpty else {
                throw CLIError(message: String(localized: "cli.chief.ask.usage", defaultValue: "Usage: fleet chief ask <message>"))
            }
            _ = try client.sendV2(method: "chief.ask", params: ["text": text, "show": !rest.contains("--no-show")])
            if !jsonOutput { print("OK") }
        case "send":
            let (from, afterFrom) = parseOption(rest, name: "--from")
            let (task, remaining) = parseOption(afterFrom, name: "--task")
            let text = Self.chiefText(remaining)
            guard !text.isEmpty else {
                throw CLIError(message: String(localized: "cli.chief.send.usage", defaultValue: "Usage: fleet chief send [--from <name>] <text>"))
            }
            let workspaceID = ProcessInfo.processInfo.environment["CMUX_WORKSPACE_ID"]
            var params: [String: Any] = ["text": text]
            params["from"] = from ?? workspaceID.map { "workspace \($0)" }
            // The sender's workspace ties the report to the task that started its agent.
            params["workspace_id"] = workspaceID
            params["task_id"] = task
            _ = try client.sendV2(method: "chief.send", params: params)
            if !jsonOutput { print("OK") }
        case "task":
            try runChiefTaskCommand(rest, client: client, jsonOutput: jsonOutput)
        case "memory":
            try runChiefMemoryCommand(rest, client: client, jsonOutput: jsonOutput)
        default:
            throw CLIError(message: String(
                format: String(localized: "cli.chief.error.unknownCommand", defaultValue: "Unknown chief command: %@. Run `fleet chief help`."),
                subcommand
            ))
        }
    }

    /// Words joined as one text; a leading `--` is dropped.
    private static func chiefText(_ words: [String]) -> String {
        var words = words
        if words.first == "--" { words.removeFirst() }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: dispatch

    func runChiefDispatchCommand(
        _ args: [String],
        client: SocketClient,
        jsonOutput: Bool,
        windowOverride: String?
    ) throws {
        if ChiefDispatchOptions.isHelpRequest(args) {
            print(Self.chiefDispatchUsage)
            return
        }
        let options = try ChiefDispatchOptions.parse(args)
        var directory = options.cwd.map { resolvePath($0) }
        // --cwd names the folder the agent works in: create it when it does not
        // exist yet, and never let the workspace open anywhere else.
        var createdDirectory = false
        if let requested = directory {
            switch ChiefDispatchOptions.prepareDirectory(requested) {
            case .ready(let created):
                createdDirectory = created
            case .failed(let reason):
                let result: [String: Any] = ["status": "failed", "cwd": requested, "reason": reason]
                if jsonOutput { print(jsonString(result)) }
                throw CLIError(message: String(
                    format: String(
                        localized: "cli.chief.dispatch.error.cwd",
                        defaultValue: "FAILED: cannot use %@ as the workspace folder: %@"
                    ),
                    requested, reason
                ))
            }
        }
        if let project = options.project {
            let resolved = try client.sendV2(method: "chief.projects", params: ["name": project])
            guard let path = resolved["path"] as? String else {
                throw CLIError(message: String(
                    format: String(localized: "cli.chief.dispatch.error.unknownProject", defaultValue: "No project matches %@."),
                    project
                ))
            }
            directory = path
        }
        let title = options.title(directory: directory)
        let launcher = try Self.writeChiefDispatchLauncher(
            agentCommand: options.agent.defaultArguments,
            prompt: options.task.trimmingCharacters(in: .whitespaces).isEmpty ? nil : options.task
        )
        var params: [String: Any] = [
            "title": title,
            "initial_input": ChiefDispatchPlan.typedCommand(launcherPath: launcher.script) + "\r",
            "focus": options.focus ?? false,
        ]
        if let directory {
            params["cwd"] = directory
            // Fail instead of starting the terminal in some other folder.
            params["require_cwd"] = true
        }
        let response: [String: Any]
        do {
            try applyWindowOrCallerContext(to: &params, client: client, windowRaw: windowOverride)
            response = try client.sendV2(method: "workspace.create", params: params)
        } catch {
            // The launcher never ran, so the task file is still on disk.
            try? FileManager.default.removeItem(atPath: launcher.directory)
            throw error
        }

        let workspaceID = response["workspace_id"] as? String ?? ""
        let workspaceRef = response["workspace_ref"] as? String ?? workspaceID
        let surfaceID = response["surface_id"] as? String
        _ = try? client.sendV2(method: "chief.started", params: [
            "workspace_id": workspaceID,
            "agent": options.agent.rawValue,
            "task": options.task,
            "kind": "dispatch",
        ])
        var result: [String: Any] = [
            "workspace_id": workspaceID,
            "workspace_ref": workspaceRef,
            "surface_id": surfaceID ?? NSNull(),
            "agent": options.agent.rawValue,
            "title": title,
            "cwd": directory ?? NSNull(),
            "created_cwd": createdDirectory,
            "status": "started",
        ]
        let failure = options.wait
            ? try waitForChiefAgent(
                agent: options.agent, expectWork: !options.task.isEmpty, workspaceID: workspaceID,
                surfaceID: surfaceID, timeout: options.timeout, client: client, result: &result
            )
            : nil
        try finishChiefLaunch(result: result, failure: failure, workspaceRef: workspaceRef, jsonOutput: jsonOutput)
    }

    // MARK: resume

    private func runChiefResumeCommand(_ args: [String], client: SocketClient, jsonOutput: Bool) throws {
        let (timeoutRaw, rest) = parseOption(args, name: "--timeout")
        guard let sessionID = rest.first(where: { !$0.hasPrefix("-") }) else {
            throw CLIError(message: String(
                localized: "cli.chief.resume.usage",
                defaultValue: "Usage: fleet chief resume <session-id> [--focus] [--no-wait] [--json]"
            ))
        }
        let timeout = timeoutRaw.flatMap(Int.init).map { min(max($0, 1), ChiefDispatchOptions.maxTimeout) }
            ?? ChiefDispatchOptions.defaultTimeout
        let response = try client.sendV2(
            method: "chief.resume",
            params: ["session_id": sessionID, "focus": rest.contains("--focus")],
            responseTimeout: 40
        )
        let workspaceID = response["workspace_id"] as? String ?? ""
        let workspaceRef = response["workspace_ref"] as? String ?? workspaceID
        var result = response
        if response["status"] as? String == "already_open" || rest.contains("--no-wait") {
            try finishChiefLaunch(result: result, failure: nil, workspaceRef: workspaceRef, jsonOutput: jsonOutput)
            return
        }
        let agent = ChiefDispatchAgent(rawValue: (response["agent"] as? String ?? "claude").lowercased()) ?? .claude
        let failure = try waitForChiefAgent(
            agent: agent, expectWork: false, workspaceID: workspaceID,
            surfaceID: response["surface_id"] as? String, timeout: timeout, client: client, result: &result
        )
        try finishChiefLaunch(result: result, failure: failure, workspaceRef: workspaceRef, jsonOutput: jsonOutput)
    }

    // MARK: tell

    private func runChiefTellCommand(_ args: [String], client: SocketClient, jsonOutput: Bool) throws {
        var words = args.filter { $0 != "--no-enter" }
        guard let target = words.first, !target.hasPrefix("-") else {
            throw CLIError(message: String(localized: "cli.chief.tell.usage", defaultValue: "Usage: fleet chief tell <workspace> <text>"))
        }
        words.removeFirst()
        let text = Self.chiefText(words)
        guard !text.isEmpty else {
            throw CLIError(message: String(localized: "cli.chief.tell.usage", defaultValue: "Usage: fleet chief tell <workspace> <text>"))
        }
        let payload = try client.sendV2(method: "chief.tell", params: [
            "workspace": target, "text": text, "enter": !args.contains("--no-enter"),
        ])
        let ref = payload["workspace_ref"] as? String ?? target
        let status = payload["status"] as? String ?? "submitted"
        if jsonOutput {
            print(jsonString(payload))
        } else {
            // submitted: the agent confirmed it; queued: accepted while the agent is busy;
            // typed: --no-enter; pending: still in the input box.
            print("\(status.uppercased()) \(ref)\((payload["detail"] as? String).map { ": " + $0 } ?? "")")
        }
        if status == "pending" {
            throw CLIError(message: String(
                localized: "cli.chief.tell.pending",
                defaultValue: "The message was typed but not submitted; it is still in the agent's input box."
            ))
        }
    }

    // MARK: memory

    private func runChiefMemoryCommand(_ args: [String], client: SocketClient, jsonOutput: Bool) throws {
        let action = args.first?.lowercased() ?? "list"
        let rest = Array(args.dropFirst())
        let payload: [String: Any]
        switch action {
        case "add":
            let text = Self.chiefText(rest)
            guard !text.isEmpty else {
                throw CLIError(message: String(localized: "cli.chief.memory.addUsage", defaultValue: "Usage: fleet chief memory add <fact>"))
            }
            payload = try client.sendV2(method: "chief.memory.add", params: ["text": text])
            if !jsonOutput { print("OK \(payload["id"] as? String ?? "")") }
        case "list":
            payload = try client.sendV2(method: "chief.memory.list")
            if !jsonOutput {
                for fact in payload["facts"] as? [[String: Any]] ?? [] {
                    print("\(fact["id"] as? String ?? "")\t\(fact["text"] as? String ?? "")")
                }
            }
        case "forget":
            guard let id = rest.first else {
                throw CLIError(message: String(localized: "cli.chief.memory.forgetUsage", defaultValue: "Usage: fleet chief memory forget <id>"))
            }
            payload = try client.sendV2(method: "chief.memory.forget", params: ["id": id])
            if !jsonOutput { print("OK") }
        case "path":
            payload = try client.sendV2(method: "chief.memory.path")
            if !jsonOutput { print(payload["directory"] as? String ?? "") }
        default:
            throw CLIError(message: String(
                format: String(localized: "cli.chief.memory.unknown", defaultValue: "Unknown memory command: %@. Use add, list, forget or path."),
                action
            ))
        }
        if jsonOutput { print(jsonString(payload)) }
    }

    private func runChiefTaskCommand(_ args: [String], client: SocketClient, jsonOutput: Bool) throws {
        let action = args.first?.lowercased() ?? "list"
        let rest = Array(args.dropFirst())
        let usage = String(
            localized: "cli.chief.task.usage",
            defaultValue: "Usage: fleet chief task list | title <id> <text> | done <id> <result> | fail <id> <result> | dismiss <id> | status <id> running|waiting | merge <id> <into-id> | note <id> <text>"
        )
        var params: [String: Any] = ["action": action]
        switch action {
        case "list":
            break
        case "title", "done", "fail", "note":
            guard let id = rest.first else { throw CLIError(message: usage) }
            params["id"] = id
            let text = Self.chiefText(Array(rest.dropFirst()))
            if action == "title" || action == "note", text.isEmpty { throw CLIError(message: usage) }
            if !text.isEmpty { params["text"] = text }
        case "dismiss":
            guard let id = rest.first else { throw CLIError(message: usage) }
            params["id"] = id
        case "status", "merge":
            guard rest.count >= 2 else { throw CLIError(message: usage) }
            params["id"] = rest[0]
            params["target"] = rest[1]
        default:
            throw CLIError(message: usage)
        }
        let payload = try client.sendV2(method: "chief.task", params: params)
        if jsonOutput {
            print(jsonString(payload))
        } else if action == "list" {
            for task in payload["tasks"] as? [[String: Any]] ?? [] {
                print("\(task["id"] as? String ?? "")\t\(task["status"] as? String ?? "")\t\(task["title"] as? String ?? "")")
            }
        } else {
            print("OK \(payload["id"] as? String ?? "") \(payload["status"] as? String ?? "")")
        }
    }

    // MARK: shared

    /// Prints the launch result and throws when the agent was not seen running.
    private func finishChiefLaunch(result: [String: Any], failure: String?, workspaceRef: String, jsonOutput: Bool) throws {
        if jsonOutput {
            print(jsonString(result))
        } else {
            let status = result["status"] as? String ?? "started"
            print("OK \(workspaceRef) \(status)\(failure.map { " \($0)" } ?? "")")
        }
        if let failure {
            throw CLIError(message: String(
                format: String(
                    localized: "cli.chief.dispatch.error.notWorking",
                    defaultValue: "The agent in %@ isn't running yet (%@). Check it with: fleet read-screen --workspace %@"
                ),
                workspaceRef, failure, workspaceRef
            ))
        }
    }

    /// Reads the new terminal until the agent shows it is working (or, when
    /// it has no task, ready for input), a screen only a person can answer
    /// stays up past the deadline, or the deadline passes. Records the
    /// outcome in `result` and returns the failure reason, if any.
    private func waitForChiefAgent(
        agent: ChiefDispatchAgent,
        expectWork: Bool,
        workspaceID: String,
        surfaceID: String?,
        timeout: Int,
        client: SocketClient,
        result: inout [String: Any]
    ) throws -> String? {
        var params: [String: Any] = ["workspace_id": workspaceID]
        if let surfaceID { params["surface_id"] = surfaceID }
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        var last = ChiefDispatchScreenReading.pending
        var readyLine: String?
        while true {
            if let payload = try? client.sendV2(method: "surface.read_text", params: params) {
                last = ChiefDispatchScreenReading.read(payload["text"] as? String ?? "", agent: agent)
            }
            switch last {
            case let .working(line):
                result["status"] = "working"
                result["evidence"] = line
                return nil
            case let .ready(line):
                readyLine = line
                // A task usually turns into work within a second or two; an idle agent is done.
                if !expectWork {
                    result["status"] = "ready"
                    result["evidence"] = line
                    return nil
                }
            case .blocked, .pending:
                break
            }
            if Date() >= deadline { break }
            usleep(400_000)
        }
        let reason: String
        switch last {
        case let .blocked(blocked): reason = blocked
        default:
            if let readyLine {
                // The prompt is up but no spinner was seen: the agent may have finished already.
                result["status"] = "ready"
                result["evidence"] = readyLine
                return nil
            }
            reason = "timeout"
        }
        result["status"] = "failed"
        result["reason"] = reason
        return reason
    }

    /// Writes the task and the launcher into a fresh private directory and returns their paths.
    private static func writeChiefDispatchLauncher(
        agentCommand: [String],
        prompt: String?
    ) throws -> (directory: String, script: String) {
        let template = FileManager.default.temporaryDirectory
            .appendingPathComponent("fleet-dispatch.XXXXXXXX", isDirectory: true).path
        var buffer = Array(template.utf8CString)
        guard let created = mkdtemp(&buffer) else {
            throw chiefDispatchIOError(template)
        }
        let directory = String(cString: created)
        let promptPath = (directory as NSString).appendingPathComponent("task.txt")
        let scriptPath = (directory as NSString).appendingPathComponent("launch.sh")
        do {
            if let prompt { try writePrivateFile(promptPath, Data(prompt.utf8)) }
            let script = ChiefDispatchPlan.launcherScript(
                agentCommand: agentCommand, promptPath: prompt == nil ? nil : promptPath, directory: directory
            )
            try writePrivateFile(scriptPath, Data(script.utf8))
        } catch {
            try? FileManager.default.removeItem(atPath: directory)
            throw error
        }
        return (directory, scriptPath)
    }

    /// Creates `path` (it must not exist) with mode 0600 and writes `data`.
    private static func writePrivateFile(_ path: String, _ data: Data) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw chiefDispatchIOError(path) }
        defer { close(fd) }
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard var base = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = write(fd, base, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw chiefDispatchIOError(path)
                }
                remaining -= written
                base = base.advanced(by: written)
            }
        }
    }

    private static func chiefDispatchIOError(_ path: String) -> CLIError {
        CLIError(message: String(
            format: String(
                localized: "cli.chief.dispatch.error.launcherFailed",
                defaultValue: "Couldn't write the agent's launcher at %@: %@"
            ),
            path, String(cString: strerror(errno))
        ))
    }
}
