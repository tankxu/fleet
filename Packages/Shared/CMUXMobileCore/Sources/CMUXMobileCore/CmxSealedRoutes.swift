import Foundation

/// Routes dialed through the encrypted local channel (``CmxLocalChannel``).
///
/// A sealed route is a `lan` route: the channel is keyed by the device's
/// pairing secret and the Mac proves itself before the device sends anything,
/// so the address itself authorizes nothing. That makes any address that
/// reaches the Mac's listener safe to dial this way, including its Tailscale
/// address and MagicDNS name, without the device-local Tailscale grant that
/// plaintext Tailscale routes need.
///
/// The Mac reports its current sealed endpoints in the signed
/// `mobile.host.status` result (`sealed_routes`), so a paired device follows
/// the Mac when its LAN address changes instead of dialing the address that
/// was in the QR code forever.
public enum CmxSealedRoutes {
    /// Defensive cap on endpoints accepted from one status result.
    public static let maximumCount = 16

    /// Priority of the first sealed route. Tailscale-reachable endpoints come
    /// first (they work at home and away), then the Mac's LAN addresses.
    public static let basePriority = 10

    /// `lan` routes for `endpoints` in order, ids `lan`, `lan_2`, …
    /// Loopback, empty, and duplicate endpoints are dropped.
    public static func routes(for endpoints: [CmxManualPairingEntry]) -> [CmxAttachRoute] {
        var seen = Set<String>()
        var routes: [CmxAttachRoute] = []
        for endpoint in endpoints {
            let host = endpoint.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty,
                  !CmxLoopbackHost().matches(host),
                  seen.insert(endpointKey(host: host, port: endpoint.port)).inserted else {
                continue
            }
            let index = routes.count
            guard index < maximumCount,
                  let route = try? CmxAttachRoute(
                      id: index == 0
                          ? CmxAttachTransportKind.lan.rawValue
                          : "\(CmxAttachTransportKind.lan.rawValue)_\(index + 1)",
                      kind: .lan,
                      endpoint: .hostPort(host: host, port: endpoint.port),
                      priority: basePriority + index * 10
                  ) else {
                continue
            }
            routes.append(route)
        }
        return routes
    }

    /// `routes` with each Tailscale `host:port` route followed by its sealed
    /// twin (same address, `lan` kind, same priority), unless a `lan` route
    /// for that address is already present.
    ///
    /// Lets a device paired before the Mac reported `sealed_routes` reach the
    /// Mac over Tailscale with its pairing instead of a Tailscale grant it may
    /// never have been given.
    public static func addingSealedTwins(to routes: [CmxAttachRoute]) -> [CmxAttachRoute] {
        var sealedEndpoints = Set(routes.compactMap { route -> String? in
            guard route.kind == .lan, case let .hostPort(host, port) = route.endpoint else { return nil }
            return endpointKey(host: host, port: port)
        })
        var result: [CmxAttachRoute] = []
        for route in routes {
            result.append(route)
            guard route.kind == .tailscale,
                  case let .hostPort(host, port) = route.endpoint,
                  sealedEndpoints.insert(endpointKey(host: host, port: port)).inserted,
                  let twin = try? CmxAttachRoute(
                      id: "\(CmxAttachTransportKind.lan.rawValue)_\(route.id)",
                      kind: .lan,
                      endpoint: route.endpoint,
                      priority: route.priority
                  ) else {
                continue
            }
            result.append(twin)
        }
        return result
    }

    /// Previous `lan` addresses kept after the reported ones.
    public static let retainedPreviousCount = 2

    /// `stored` with `reported`, the Mac's current sealed routes, in front of
    /// its `lan` routes. The most recent ``retainedPreviousCount`` stored `lan`
    /// addresses the Mac did not report are kept after them (ids
    /// `lan_previous_1`, …): a Mac reporting from another network usually
    /// gets its home address back, and a LAN-only device would otherwise have
    /// no route left to learn it from. Returns `stored` unchanged when
    /// `reported` is empty (an older Mac that does not report them).
    public static func mergingReportedRoutes(
        _ reported: [CmxAttachRoute],
        into stored: [CmxAttachRoute]
    ) -> [CmxAttachRoute] {
        guard !reported.isEmpty else { return stored }
        var seen = Set(reported.compactMap(hostPortKey))
        let lastPriority = reported.map(\.priority).max() ?? basePriority
        var previous: [CmxAttachRoute] = []
        for route in stored.filter({ $0.kind == .lan }).sorted(by: { $0.priority < $1.priority }) {
            guard previous.count < retainedPreviousCount,
                  let key = hostPortKey(route),
                  seen.insert(key).inserted,
                  let kept = try? CmxAttachRoute(
                      id: "\(CmxAttachTransportKind.lan.rawValue)_previous_\(previous.count + 1)",
                      kind: .lan,
                      endpoint: route.endpoint,
                      priority: lastPriority + (previous.count + 1) * 10
                  ) else {
                continue
            }
            previous.append(kept)
        }
        return reported + previous + stored.filter { $0.kind != .lan }
    }

    private static func hostPortKey(_ route: CmxAttachRoute) -> String? {
        guard case let .hostPort(host, port) = route.endpoint else { return nil }
        return endpointKey(host: host, port: port)
    }

    private static func endpointKey(host: String, port: Int) -> String {
        "\(host.lowercased())|\(port)"
    }
}
