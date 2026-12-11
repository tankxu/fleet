public import Foundation

/// The live state Fleet prepends to each Chief turn: what is open now
/// (`<fleet-state>`) and what changed since the last turn (`<fleet-events>`).
///
/// Built by the app from its own records (workspaces, agent lifecycle,
/// notifications), so the model learns about every agent's progress without
/// spending a tool call or reading a screen.
public struct FleetChiefState: Sendable, Equatable {
    /// One agent running in a workspace.
    public struct Agent: Sendable, Equatable, Codable {
        /// `claude`, `codex`, …
        public var kind: String
        /// `working`, `needs-input`, `idle` or `unknown`.
        public var state: String
        public var sessionID: String?
        /// The agent's last message or notification text, trimmed.
        public var lastMessage: String?

        public init(kind: String, state: String, sessionID: String? = nil, lastMessage: String? = nil) {
            self.kind = kind
            self.state = state
            self.sessionID = sessionID
            self.lastMessage = lastMessage
        }
    }

    /// One open workspace.
    public struct Workspace: Sendable, Equatable, Codable {
        public var ref: String
        public var id: String
        public var title: String
        public var directory: String?
        /// The workspace the user has selected in its window.
        public var isSelected: Bool
        /// Started or resumed by Chief (`fleet chief tell` works on it).
        public var startedByChief: Bool
        public var agents: [Agent]

        public init(ref: String, id: String, title: String, directory: String?, isSelected: Bool,
                    startedByChief: Bool, agents: [Agent]) {
            self.ref = ref
            self.id = id
            self.title = title
            self.directory = directory
            self.isSelected = isSelected
            self.startedByChief = startedByChief
            self.agents = agents
        }
    }

    /// Something that happened since the last turn.
    public struct Event: Sendable, Equatable, Codable {
        public var date: Date
        /// `finished`, `needs-input`, `started`, `closed`, `notification`.
        public var kind: String
        public var workspaceRef: String?
        public var workspaceTitle: String?
        public var text: String?

        public init(date: Date, kind: String, workspaceRef: String?, workspaceTitle: String?, text: String?) {
            self.date = date
            self.kind = kind
            self.workspaceRef = workspaceRef
            self.workspaceTitle = workspaceTitle
            self.text = text
        }
    }

    public var workspaces: [Workspace]
    public var events: [Event]

    public init(workspaces: [Workspace], events: [Event]) {
        self.workspaces = workspaces
        self.events = events
    }

    /// Caps that keep the block small enough to send every turn.
    public static let maxWorkspaces = 60
    public static let maxEvents = 30
    public static let maxMessageCharacters = 240

    /// The text prepended to the user's message.
    public func render(timeZone: TimeZone = .current) -> String {
        var lines = ["<fleet-state>"]
        if workspaces.isEmpty {
            lines.append("(no workspaces open)")
        }
        for workspace in workspaces.prefix(Self.maxWorkspaces) {
            var head = "- \(workspace.ref) \"\(Self.oneLine(workspace.title, limit: 80))\""
            if let directory = workspace.directory, !directory.isEmpty { head += " \(directory)" }
            var flags: [String] = []
            if workspace.isSelected { flags.append("on screen") }
            if workspace.startedByChief { flags.append("started by you") }
            if !flags.isEmpty { head += " [\(flags.joined(separator: ", "))]" }
            lines.append(head)
            for agent in workspace.agents {
                var line = "  - \(agent.kind): \(agent.state)"
                if let session = agent.sessionID, !session.isEmpty { line += " (session \(session))" }
                if let message = agent.lastMessage.map({ Self.oneLine($0, limit: Self.maxMessageCharacters) }), !message.isEmpty {
                    line += " — last: \(message)"
                }
                lines.append(line)
            }
        }
        if workspaces.count > Self.maxWorkspaces {
            lines.append("- … and \(workspaces.count - Self.maxWorkspaces) more (`fleet chief status --json`)")
        }
        lines.append("</fleet-state>")
        if !events.isEmpty {
            lines.append("<fleet-events>")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "HH:mm"
            let shown = events.suffix(Self.maxEvents)
            if events.count > shown.count {
                lines.append("- (\(events.count - shown.count) earlier events left out)")
            }
            for event in shown {
                var line = "- \(formatter.string(from: event.date)) \(event.kind)"
                switch (event.workspaceRef, event.workspaceTitle) {
                case let (ref?, title?): line += " \(ref) \"\(Self.oneLine(title, limit: 80))\""
                case let (ref?, nil): line += " \(ref)"
                case let (nil, title?): line += " \"\(Self.oneLine(title, limit: 80))\""
                default: break
                }
                if let text = event.text.map({ Self.oneLine($0, limit: Self.maxMessageCharacters) }), !text.isEmpty {
                    line += ": \(text)"
                }
                lines.append(line)
            }
            lines.append("</fleet-events>")
        }
        return lines.joined(separator: "\n")
    }

    /// `text` on one line, without the block's own tags, cut to `limit` characters.
    public static func oneLine(_ text: String, limit: Int) -> String {
        var collapsed = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        for tag in ["<fleet-state>", "</fleet-state>", "<fleet-events>", "</fleet-events>", "<memory-update>", "</memory-update>"] {
            collapsed = collapsed.replacingOccurrences(of: tag, with: "")
        }
        collapsed = collapsed.trimmingCharacters(in: .whitespaces)
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }
}
