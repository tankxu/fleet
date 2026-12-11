internal import CMUXMobileCore

/// Chief access for the shell store: Fleet's chat agent on the connected Mac.
extension MobileShellComposite {
    /// Whether the connected Mac serves Chief's chat (`chief.v1`).
    public var supportsChief: Bool {
        supportedHostCapabilities.contains(ChiefMobileWire.capability)
    }

    /// Whether the connected Mac takes files and images sent to Chief (`chief.attachments.v1`).
    public var supportsChiefAttachments: Bool {
        supportedHostCapabilities.contains(ChiefMobileWire.attachmentsCapability)
    }

    /// Whether the connected Mac serves Chief's task list (`chief.tasks.v1`).
    public var supportsChiefTasks: Bool {
        supportedHostCapabilities.contains(ChiefMobileWire.tasksCapability)
    }

    /// A Chief source bound to the current connection, or `nil` when not
    /// connected or the Mac does not serve Chief. Make a new one whenever
    /// ``agentChatEventSourceIdentity`` changes (a reconnect).
    public func makeChiefSource() -> MobileChiefSource? {
        guard supportsChief, connectionState == .connected, let client = remoteClientForAgentChat else { return nil }
        return MobileChiefSource(client: client)
    }
}
