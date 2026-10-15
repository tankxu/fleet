import Darwin
import Foundation

/// The Mac's private IPv4 addresses on non-Tailscale interfaces (LAN,
/// WireGuard), advertised in the pairing QR as `l=` endpoints for devices that
/// cannot run Tailscale.
///
/// IPv4 only: the clients this exists for (ESP32, small embedded Linux) handle
/// IPv4 best, and RFC 1918 ranges cover home LANs and typical WireGuard
/// tunnels. Tailscale's CGNAT range is deliberately excluded; those addresses
/// already ride the QR as `r=` routes.
struct MobileLocalNetworkAddresses {
    /// Private IPv4 hosts on interfaces that are up, running, and not loopback.
    func hosts() -> [String] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(interfaces) }
        var hosts: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0,
                  flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0,
                  let address = current.pointee.ifa_addr,
                  Int32(address.pointee.sa_family) == AF_INET else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let host = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inet -> String? in
                var addr = inet.pointee.sin_addr
                guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil else { return nil }
                return String(cString: buffer)
            }
            if let host, Self.isPrivateIPv4(host), !hosts.contains(host) {
                hosts.append(host)
            }
        }
        return hosts
    }

    /// Whether `host` is an RFC 1918 address (10/8, 172.16/12, 192.168/16).
    static func isPrivateIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        default: return false
        }
    }
}
