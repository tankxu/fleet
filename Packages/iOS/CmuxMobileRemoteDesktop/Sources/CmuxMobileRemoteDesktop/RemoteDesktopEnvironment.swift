public import SwiftUI

private struct RemoteDesktopNetworkKey: EnvironmentKey {
    static let defaultValue = RemoteDesktopNetwork()
}

public extension EnvironmentValues {
    /// How remote desktop video reaches the Mac; the app sets the in-app
    /// Tailscale node here so tailnet addresses work without the system VPN.
    var remoteDesktopNetwork: RemoteDesktopNetwork {
        get { self[RemoteDesktopNetworkKey.self] }
        set { self[RemoteDesktopNetworkKey.self] = newValue }
    }
}
