internal import CMUXMobileCore

/// Remote desktop access for the shell store: view and control the connected Mac's screen.
extension MobileShellComposite {
    /// Whether the connected Mac serves remote desktop (`remote_desktop.v1`).
    public var supportsRemoteDesktop: Bool {
        supportedHostCapabilities.contains(RemoteDesktopMobileWire.capability)
    }

    /// A remote desktop source bound to the current connection, or `nil` when
    /// not connected or the Mac does not serve remote desktop.
    ///
    /// Video goes over UDP to the Mac's address on the current route when the
    /// route has one (LAN or Tailscale); otherwise it rides the RPC connection.
    public func makeRemoteDesktopSource() -> MobileRemoteDesktopSource? {
        guard supportsRemoteDesktop, connectionState == .connected, let client = remoteClientForAgentChat else {
            return nil
        }
        var macHost: String?
        if case let .hostPort(host, _)? = activeRoute?.endpoint {
            macHost = host
        }
        return MobileRemoteDesktopSource(client: client, macHost: macHost)
    }
}
