/// Opens UDP paths through an in-app Tailscale node, for traffic that must
/// not wait on retransmissions (remote desktop video).
public protocol CmxTailnetDatagramDialing: Sendable {
    /// A connected datagram socket descriptor to `host:port` over the in-app
    /// node, or `nil` when the node is not running. Each `send` on it is one
    /// UDP datagram and each `recv` returns one; the caller closes it.
    ///
    /// - Parameters:
    ///   - host: A Tailscale address (``CmxTailnetAddress/contains(_:)``).
    ///   - port: The UDP port.
    func datagramSocket(host: String, port: Int) async -> Int32?
}
