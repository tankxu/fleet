import CmuxAgentChat
import Foundation

/// Which view a coding-agent session opens in: Claude Code sessions open in
/// the chat view unless the user switched that session to the terminal, and
/// the choice survives leaving the workspace and relaunching the app.
///
/// The choice is kept per session, not globally: a quick look at one
/// session's terminal (a `/model` menu, a TUI prompt) should not move every
/// other Claude Code session to the terminal. Only sessions switched to the
/// terminal are stored, newest last, capped at ``maxRemembered``.
struct AgentChatViewMemory {
    static let maxRemembered = 200
    private static let terminalSessionsKey = "fleet.mobile.agentChat.terminalSessions.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether `session` opens in the chat view on its own. Codex, other
    /// agents, plain terminals and ended sessions keep opening in the terminal.
    func opensInChat(_ session: ChatSessionDescriptor) -> Bool {
        Self.defaultsToChat(session) && !terminalSessions.contains(session.id)
    }

    /// Records the view the user switched `session` to.
    func remember(chat: Bool, for session: ChatSessionDescriptor) {
        guard Self.defaultsToChat(session) else { return }
        var sessions = terminalSessions.filter { $0 != session.id }
        if !chat { sessions.append(session.id) }
        if sessions.count > Self.maxRemembered { sessions.removeFirst(sessions.count - Self.maxRemembered) }
        defaults.set(sessions, forKey: Self.terminalSessionsKey)
    }

    private static func defaultsToChat(_ session: ChatSessionDescriptor) -> Bool {
        session.kind == .agent && session.agentKind == .claude && session.state != .ended
    }

    private var terminalSessions: [String] {
        defaults.stringArray(forKey: Self.terminalSessionsKey) ?? []
    }
}
