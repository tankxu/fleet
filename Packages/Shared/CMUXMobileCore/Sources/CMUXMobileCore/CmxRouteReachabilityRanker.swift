import Foundation

/// Puts the routes that answer right now ahead of the ones that do not.
///
/// A paired Mac is usually reachable at several addresses: its Tailscale IP
/// and MagicDNS name, its LAN addresses, its Bonjour `.local` name. Which of
/// them work depends on where the phone is and whether its Tailscale is on,
/// and a dead address does not fail fast: a Tailscale address on a phone
/// whose Tailscale is off, or a home LAN address away from home, silently
/// drops the TCP SYN until the connect timeout. Dialing routes one by one in
/// priority order lets one such address consume the whole reconnect window
/// before the working one is ever tried.
///
/// The ranker probes every distinct `host:port` concurrently with a short
/// deadline and returns the routes reordered as: answered (in their original
/// order), still unknown, then failed. It never drops a route, so a probe
/// that is wrong only costs ordering, never reachability. It returns as soon
/// as the first route in the original order that has not failed has answered,
/// or a short grace period after any route answered, so a reachable
/// high-priority route costs one round trip and a black-holed one at most
/// ``defaultGraceNanoseconds``.
public struct CmxRouteReachabilityRanker: Sendable {
    /// Per-probe connect deadline.
    public static let defaultProbeTimeoutNanoseconds: UInt64 = 2_500_000_000
    /// How long to keep waiting for higher-priority routes once a lower one answered.
    public static let defaultGraceNanoseconds: UInt64 = 300_000_000

    private let pinger: any CmxRoutePinging
    private let probeTimeoutNanoseconds: UInt64
    private let graceNanoseconds: UInt64

    public init(
        pinger: any CmxRoutePinging,
        probeTimeoutNanoseconds: UInt64 = Self.defaultProbeTimeoutNanoseconds,
        graceNanoseconds: UInt64 = Self.defaultGraceNanoseconds
    ) {
        self.pinger = pinger
        self.probeTimeoutNanoseconds = max(1, probeTimeoutNanoseconds)
        self.graceNanoseconds = graceNanoseconds
    }

    /// Whether probing `routes` can change anything: at least two distinct
    /// `host:port` endpoints.
    public static func canRank(_ routes: [CmxAttachRoute]) -> Bool {
        Set(routes.compactMap(endpointKey)).count >= 2
    }

    /// `routes` reordered by what answers now. See the type documentation.
    public func rank(_ routes: [CmxAttachRoute]) async -> [CmxAttachRoute] {
        guard Self.canRank(routes) else { return routes }
        var probeRoutes: [String: CmxAttachRoute] = [:]
        var probeOrder: [String] = []
        for route in routes {
            guard let key = Self.endpointKey(route), probeRoutes[key] == nil else { continue }
            probeRoutes[key] = route
            probeOrder.append(key)
        }
        let pinger = pinger
        let timeout = probeTimeoutNanoseconds
        let grace = graceNanoseconds
        // Unstructured probe tasks feeding a stream: the ranker returns as
        // soon as the order is settled and never waits for a straggling probe
        // (a connect that ignores cancellation) to unwind.
        let (events, continuation) = AsyncStream<ProbeEvent>.makeStream()
        var tasks: [Task<Void, Never>] = []
        for key in probeOrder {
            guard let route = probeRoutes[key] else { continue }
            tasks.append(Task {
                let result = await pinger.ping(route, timeoutNanoseconds: timeout)
                continuation.yield(.probed(key: key, answered: result.isListening))
            })
        }
        // Backstop: a pinger that overruns its deadline must not hold the dial.
        tasks.append(Task {
            try? await Task.sleep(nanoseconds: timeout &+ grace)
            continuation.yield(.deadline)
        })
        defer {
            for task in tasks { task.cancel() }
            continuation.finish()
        }
        var outcomes: [String: Outcome] = [:]
        var graceStarted = false
        eventLoop: for await event in events {
            switch event {
            case .deadline, .graceElapsed:
                break eventLoop
            case let .probed(key, answered):
                outcomes[key] = answered ? .answered : .failed
            }
            if Self.isSettled(probeOrder: probeOrder, outcomes: outcomes) {
                break eventLoop
            }
            if !graceStarted, outcomes.values.contains(.answered) {
                graceStarted = true
                tasks.append(Task {
                    try? await Task.sleep(nanoseconds: grace)
                    continuation.yield(.graceElapsed)
                })
            }
        }
        return Self.ordered(routes, outcomes: outcomes)
    }

    /// Whether more probe results cannot change the order: every probe is
    /// done, or the first endpoint that has not failed has answered.
    static func isSettled(probeOrder: [String], outcomes: [String: Outcome]) -> Bool {
        for key in probeOrder {
            switch outcomes[key] {
            case .failed?:
                continue
            case .answered?:
                return true
            case nil:
                return false
            }
        }
        return true
    }

    /// Answered routes, then unprobed or unknown ones, then failed ones, each
    /// group keeping the original order.
    static func ordered(_ routes: [CmxAttachRoute], outcomes: [String: Outcome]) -> [CmxAttachRoute] {
        func rank(_ route: CmxAttachRoute) -> Int {
            switch endpointKey(route).flatMap({ outcomes[$0] }) {
            case .answered?: 0
            case nil: 1
            case .failed?: 2
            }
        }
        return routes.enumerated()
            .sorted { left, right in
                let leftRank = rank(left.element)
                let rightRank = rank(right.element)
                return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
            }
            .map(\.element)
    }

    static func endpointKey(_ route: CmxAttachRoute) -> String? {
        guard case let .hostPort(host, port) = route.endpoint else { return nil }
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : "\(normalized)|\(port)"
    }

    enum Outcome: Sendable, Equatable {
        case answered
        case failed
    }

    private enum ProbeEvent: Sendable {
        case probed(key: String, answered: Bool)
        case graceElapsed
        case deadline
    }
}
