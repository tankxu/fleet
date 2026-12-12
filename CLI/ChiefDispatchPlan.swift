import Foundation

/// The socket-free half of `fleet chief dispatch` and `fleet chief resume`:
/// argument parsing, the launcher script that hands the agent its task, and
/// reading a terminal for proof that the agent is working or ready.
///
/// Ported from upstream cmux (`CLI/ChiefDispatchPlan.swift`). The task never
/// passes through a shell parser: the CLI writes it to a private file (mode
/// 0600 in a fresh 0700 directory) and the new terminal types one fixed
/// line, `/bin/sh '<dir>/launch.sh'`. The launcher reads the file into a
/// variable, deletes the directory and `exec`s the agent with the task as one
/// argv element, so quotes, `$`, backticks and newlines arrive unchanged.
///
/// This file must not use `CMUXCLI` or the socket client.
enum ChiefDispatchAgent: String, CaseIterable, Equatable {
    case claude
    case codex

    /// The command line used before any task argument.
    var defaultArguments: [String] {
        switch self {
        case .claude: return ["claude"]
        case .codex: return ["codex"]
        }
    }
}

/// Parsed `fleet chief dispatch` arguments.
struct ChiefDispatchOptions: Equatable {
    static let defaultTimeout = 45
    static let maxTimeout = 600
    /// macOS caps argv plus environment near 1 MiB; stay far below it.
    static let maxPromptBytes = 200_000

    var agent: ChiefDispatchAgent = .claude
    var name: String?
    var project: String?
    var cwd: String?
    /// nil: the caller passed neither `--focus` nor `--no-focus` (background).
    var focus: Bool?
    var wait = true
    var timeout = ChiefDispatchOptions.defaultTimeout
    /// The task; empty starts the agent without one.
    var task = ""

    enum DirectoryPreparation: Equatable {
        /// The folder exists (`created` when this call made it).
        case ready(created: Bool)
        case failed(reason: String)
    }

    /// Makes sure `path` is a folder the workspace can open in: an existing
    /// folder is used as is, a missing one is created with its parents, and
    /// anything else (a file there, no permission) is a failure with a reason.
    static func prepareDirectory(_ path: String, fileManager: FileManager = .default) -> DirectoryPreparation {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDirectory) {
            return isDirectory.boolValue ? .ready(created: false) : .failed(reason: "a file, not a folder, exists at that path")
        }
        do {
            try fileManager.createDirectory(atPath: path, withIntermediateDirectories: true)
            return .ready(created: true)
        } catch {
            return .failed(reason: (error as NSError).localizedDescription)
        }
    }

    /// Whether the arguments ask for help: `--help` or `-h` before `--`.
    static func isHelpRequest(_ args: [String]) -> Bool {
        let flags = args.firstIndex(of: "--").map { args[..<$0] } ?? args[...]
        return flags.contains("--help") || flags.contains("-h")
    }

    /// Parses the arguments after `fleet chief dispatch`. Value flags take
    /// `--flag value` or `--flag=value`; everything after `--` is the task.
    static func parse(_ args: [String]) throws -> ChiefDispatchOptions {
        var options = ChiefDispatchOptions()
        var words: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                words.append(contentsOf: args[(index + 1)...])
                break
            }
            var flag = arg
            var inlineValue: String?
            if arg.hasPrefix("--"), let equals = arg.firstIndex(of: "=") {
                flag = String(arg[..<equals])
                inlineValue = String(arg[arg.index(after: equals)...])
            }
            func value() throws -> String {
                if let inlineValue { return inlineValue }
                guard index + 1 < args.count else {
                    throw CLIError(message: String(
                        format: String(localized: "cli.chief.error.missingValue", defaultValue: "%@ needs a value."),
                        flag
                    ))
                }
                index += 1
                return args[index]
            }
            switch flag {
            case "--agent":
                let raw = try value()
                guard let agent = ChiefDispatchAgent(rawValue: raw.lowercased()) else {
                    throw CLIError(message: String(
                        format: String(
                            localized: "cli.chief.dispatch.error.unknownAgent",
                            defaultValue: "Unknown agent: %@. Use claude or codex."
                        ),
                        raw
                    ))
                }
                options.agent = agent
            case "--name":
                let name = try value().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !name.contains(where: \.isNewline) else {
                    throw CLIError(message: String(
                        localized: "cli.chief.dispatch.error.invalidName",
                        defaultValue: "--name needs a one-line title."
                    ))
                }
                options.name = name
            case "--project":
                options.project = try value()
            case "--cwd":
                options.cwd = try value()
            case "--timeout":
                let raw = try value()
                guard let seconds = Int(raw), seconds > 0, seconds <= maxTimeout else {
                    throw CLIError(message: String(
                        localized: "cli.chief.dispatch.error.invalidTimeout",
                        defaultValue: "--timeout must be a whole number of seconds from 1 to 600."
                    ))
                }
                options.timeout = seconds
            case "--no-wait":
                options.wait = false
            case "--focus":
                options.focus = true
            case "--no-focus":
                options.focus = false
            case "--json":
                break
            default:
                if arg.hasPrefix("--") {
                    throw CLIError(message: String(
                        format: String(localized: "cli.chief.error.unknownFlag", defaultValue: "Unknown flag: %@"),
                        arg
                    ))
                }
                words.append(arg)
            }
            index += 1
        }
        if options.cwd != nil, options.project != nil {
            throw CLIError(message: String(
                localized: "cli.chief.dispatch.error.cwdAndProject",
                defaultValue: "Use --project or --cwd, not both."
            ))
        }
        options.task = try normalizedTask(words.joined(separator: " "))
        return options
    }

    /// The task as the agent receives it: trimmed, empty allowed (no task),
    /// and a leading `-` gets a space so the agent can't read it as a flag.
    static func normalizedTask(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= maxPromptBytes, !trimmed.contains("\0") else {
            throw CLIError(message: String(
                localized: "cli.chief.dispatch.error.promptTooLong",
                defaultValue: "The task is too long (over 200,000 bytes) or contains a NUL byte. Put the details in a file and tell the agent to read it."
            ))
        }
        return trimmed.hasPrefix("-") ? " " + trimmed : trimmed
    }

    /// The workspace title: `--name`, else the task's first line, else the folder name.
    func title(directory: String?) -> String {
        if let name { return name }
        if !task.trimmingCharacters(in: .whitespaces).isEmpty { return Self.defaultTitle(for: task) }
        if let directory { return URL(fileURLWithPath: directory).lastPathComponent }
        return agent.rawValue
    }

    static func defaultTitle(for prompt: String, limit: Int = 40) -> String {
        let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let collapsed = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed.isEmpty ? "agent" : collapsed }
        return String(collapsed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Files and command lines `fleet chief dispatch` builds.
enum ChiefDispatchPlan {
    /// One POSIX shell word: always single-quoted, each `'` spliced as `'"'"'`.
    static func shellWord(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// The launcher `/bin/sh` runs in the new terminal. It reads the task,
    /// removes the private directory (task file and itself) and replaces
    /// itself with the agent, so the agent's argv holds the task as one word.
    /// Without a task file the agent starts with no prompt.
    static func launcherScript(agentCommand: [String], promptPath: String?, directory: String) -> String {
        let command = agentCommand.map(shellWord).joined(separator: " ")
        guard let promptPath else {
            return """
            #!/bin/sh
            # Written by fleet chief dispatch. Starts the agent, then removes itself.
            rm -rf -- \(shellWord(directory))
            exec \(command)

            """
        }
        return """
        #!/bin/sh
        # Written by fleet chief dispatch. Hands the agent its task, then removes itself.
        prompt=$(cat -- \(shellWord(promptPath))) || exit 1
        rm -rf -- \(shellWord(directory))
        exec \(command) "$prompt"

        """
    }

    /// The line typed into the new terminal's shell. It parses the same in
    /// zsh, bash and fish; the leading space keeps it out of shell history
    /// where `HIST_IGNORE_SPACE`-style settings are on.
    static func typedCommand(launcherPath: String) -> String {
        " /bin/sh " + shellWord(launcherPath)
    }
}

/// What a terminal shows about a just-launched agent.
enum ChiefDispatchScreenReading: Equatable {
    /// The agent's activity line (`✻ Thinking… (3s · esc to interrupt)`).
    case working(String)
    /// The agent is up and waiting for input (its prompt box is on screen).
    case ready(String)
    /// The agent stopped at a screen only a person should answer, or never started.
    case blocked(reason: String)
    /// Nothing conclusive yet.
    case pending

    /// Reads a terminal screen for `agent`.
    ///
    /// Working needs the agent's own activity line: Codex's `Working (…)`
    /// row, or a Claude Code spinner row, each with an elapsed timer or
    /// "esc to interrupt". Claude's status bar (which always says "esc to
    /// interrupt") is not proof. Trust, bypass-mode and sign-in screens are
    /// reported, never answered.
    static func read(_ screen: String, agent: ChiefDispatchAgent) -> ChiefDispatchScreenReading {
        let lines = screen.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines {
            let lower = line.lowercased()
            if agent == .claude, isClaudeStatusBar(line) { continue }
            let hasTimer = lower.range(of: #"\(\s*(?:\d+(?:\.\d+)?\s*[hms]\s*)+"#, options: .regularExpression) != nil
            let hasInterrupt = lower.range(of: #"\besc to (?:interrupt|cancel)\b"#, options: .regularExpression) != nil
            guard hasTimer || hasInterrupt else { continue }
            switch agent {
            case .codex:
                if line.range(of: #"^(?:[•●·]\s*)?Working\s*\("#, options: .regularExpression) != nil {
                    return .working(line)
                }
            case .claude:
                if line.range(of: #"^[✢✳✶✻✽·*⏸⏵]"#, options: .regularExpression) != nil {
                    return .working(line)
                }
            }
        }
        let joined = lines.joined(separator: " ")
        if agent == .claude,
           joined.contains("No, exit"),
           joined.contains("Yes, I trust this folder") || joined.contains("Do you trust the files in this folder")
            || joined.contains("Bypass Permissions mode") {
            return .blocked(reason: "trust_prompt")
        }
        if agent == .claude, lines.contains(where: { line in
            let lower = line.lowercased()
            return line.hasPrefix("⎿") && lower.contains("not logged in") && lower.contains("/login")
        }) {
            return .blocked(reason: "sign_in")
        }
        if agent == .codex, joined.contains("Sign in with ChatGPT") {
            return .blocked(reason: "sign_in")
        }
        let program = agent.rawValue
        if lines.contains(where: { line in
            (line.range(of: #"^(?:zsh|bash|sh|fish): (?:command not found|Unknown command)"#, options: .regularExpression) != nil
                && line.contains(program))
                || line.contains("exec: \(program): not found")
                || line.hasSuffix("\(program): command not found")
        }) {
            return .blocked(reason: "agent_not_found")
        }
        if let prompt = readyLine(lines, agent: agent) {
            return .ready(prompt)
        }
        return .pending
    }

    /// The line that shows the agent's input prompt is up.
    private static func readyLine(_ lines: [String], agent: ChiefDispatchAgent) -> String? {
        switch agent {
        case .claude:
            return lines.first { line in
                line.contains("? for shortcuts") || isClaudeStatusBar(line)
                    || line.range(of: #"^│?\s*[>❯]\s"#, options: .regularExpression) != nil && lines.contains { $0.hasPrefix("╰") || $0.hasPrefix("─") }
            }
        case .codex:
            return lines.first { line in
                line.contains("⏎ send") || line.contains("? for shortcuts") || line.hasPrefix("› ")
            }
        }
    }

    private static func isClaudeStatusBar(_ line: String) -> Bool {
        line.lowercased().contains("shift+tab to cycle") || line.hasPrefix("⏵⏵")
    }
}
