public import CMUXMobileCore
public import CmuxMobileTransport
public import Foundation

/// The control plane of a remote desktop session: the mobile RPC calls the
/// viewer needs, implemented by the shell over the paired connection.
public protocol RemoteDesktopControlling: Sendable {
    /// The Mac's address on the current route, for the UDP video channel;
    /// `nil` when the route has no plain address (video then uses RPC events).
    var macHost: String? { get }

    func list() async throws -> RemoteDesktopMobileList
    func start(_ request: RemoteDesktopStartRequest) async throws -> RemoteDesktopStartReply
    func stop(sessionID: String) async
    func send(_ events: [RemoteDesktopInputEvent], sessionID: String) async throws
    func requestKeyframe(sessionID: String) async
    func useEvents(sessionID: String) async throws
    func ackFrame(_ frame: UInt32, sessionID: String) async
    /// Frames pushed as RPC events (the fallback path).
    func frameEvents() async -> AsyncStream<RemoteDesktopFrameEvent>
    /// Stream state changes pushed by the Mac.
    func stateEvents() async -> AsyncStream<RemoteDesktopStateEvent>
}

/// How the viewer reaches the Mac over UDP.
public struct RemoteDesktopNetwork: Sendable {
    /// The in-app Tailscale node, when the app runs one; tailnet addresses are
    /// dialed through it instead of the system network.
    public var tailnet: (any CmxTailnetDatagramDialing)?

    public init(tailnet: (any CmxTailnetDatagramDialing)? = nil) {
        self.tailnet = tailnet
    }
}
