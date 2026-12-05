internal import CMUXMobileCore

/// Chief access for the shell store: Fleet's chat agent on the connected Mac.
extension MobileShellComposite {
    /// Whether the connected Mac serves Chief's chat (`chief.v1`).
    public var supportsChief: Bool {
        supportedHostCapabilities.contains(ChiefMobileWire.capability)
    }

    /// A Chief source bound to the current connection, or `nil` when not
    /// connected or the Mac does not serve Chief. Make a new one whenever
    /// ``agentChatEventSourceIdentity`` changes (a reconnect).
    public func makeChiefSource() -> MobileChiefSource? {
        guard supportsChief, connectionState == .connected, let client = remoteClientForAgentChat else { return nil }
        return MobileChiefSource(client: client)
    }
}
