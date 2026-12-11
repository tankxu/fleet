public import CMUXMobileCore

/// Dials tailnet addresses through an in-app Tailscale node instead of the
/// system's network interfaces, so a phone without the Tailscale VPN can still
/// reach a Mac's 100.x address.
public protocol CmxTailnetDialing: Sendable {
    /// A transport to `host:port` over the in-app node, or `nil` when the node
    /// is not running (the caller then dials the ordinary way).
    ///
    /// - Parameters:
    ///   - host: A Tailscale address (``CmxTailnetAddress/contains(_:)``).
    ///   - port: The TCP port.
    func transport(host: String, port: Int) async -> (any CmxByteTransport)?
}

/// Tailscale's address ranges: 100.64.0.0/10 and fd7a:115c:a1e0::/48.
public enum CmxTailnetAddress {
    /// Whether `host` is a numeric address a tailnet node can have.
    public static func contains(_ host: String) -> Bool {
        var host = host.trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4 {
            let values = octets.compactMap { UInt8($0) }
            return values.count == 4 && values[0] == 100 && (64...127).contains(values[1])
        }
        return host.lowercased().hasPrefix("fd7a:115c:a1e0:")
    }
}
