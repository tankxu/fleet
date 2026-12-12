import CmuxAgentChat
import Foundation
import Testing
@testable import CmuxMobileShellUI

@Suite struct AgentChatViewMemoryTests {
    /// A scoped defaults suite so tests never touch `.standard`.
    private func makeMemory(_ name: String) throws -> AgentChatViewMemory {
        let suiteName = "AgentChatViewMemoryTests.\(name)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return AgentChatViewMemory(defaults: defaults)
    }

    private func session(_ id: String, _ agent: ChatAgentKind = .claude, kind: ChatSessionKind = .agent,
                         state: ChatAgentState = .idle) -> ChatSessionDescriptor {
        ChatSessionDescriptor(id: id, agentKind: agent, kind: kind, terminalID: "t-\(id)", state: state)
    }

    @Test func claudeCodeOpensInChatByDefault() throws {
        let memory = try makeMemory("default")
        #expect(memory.opensInChat(session("a")))
    }

    @Test func codexOtherAgentsTerminalsAndEndedSessionsKeepTheTerminal() throws {
        let memory = try makeMemory("others")
        #expect(!memory.opensInChat(session("a", .codex)))
        #expect(!memory.opensInChat(session("b", .other("gemini"))))
        #expect(!memory.opensInChat(session("c", kind: .terminal)))
        #expect(!memory.opensInChat(session("d", state: .ended)))
    }

    @Test func aSwitchToTheTerminalIsRememberedForThatSessionOnly() throws {
        let memory = try makeMemory("perSession")
        memory.remember(chat: false, for: session("a"))
        #expect(!memory.opensInChat(session("a")))
        #expect(memory.opensInChat(session("b")))
        memory.remember(chat: true, for: session("a"))
        #expect(memory.opensInChat(session("a")))
    }

    @Test func theChoiceSurvivesANewInstance() throws {
        let suiteName = "AgentChatViewMemoryTests.relaunch"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        AgentChatViewMemory(defaults: defaults).remember(chat: false, for: session("a"))
        #expect(!AgentChatViewMemory(defaults: defaults).opensInChat(session("a")))
    }

    @Test func codexSwitchesAreNotStored() throws {
        let suiteName = "AgentChatViewMemoryTests.codex"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        AgentChatViewMemory(defaults: defaults).remember(chat: false, for: session("a", .codex))
        #expect(defaults.object(forKey: "fleet.mobile.agentChat.terminalSessions.v1") == nil)
    }

    @Test func onlyTheNewestSwitchesAreKept() throws {
        let memory = try makeMemory("cap")
        for index in 0...AgentChatViewMemory.maxRemembered {
            memory.remember(chat: false, for: session("s\(index)"))
        }
        #expect(memory.opensInChat(session("s0")))
        #expect(!memory.opensInChat(session("s1")))
        #expect(!memory.opensInChat(session("s\(AgentChatViewMemory.maxRemembered)")))
    }
}
