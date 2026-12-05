import Foundation
import Testing
@testable import CMUXMobileCore

@Suite struct CmxRouteReachabilityRankerTests {
    private func route(_ id: String, _ host: String, _ port: Int = 58465, priority: Int, kind: CmxAttachTransportKind = .lan) throws -> CmxAttachRoute {
        try CmxAttachRoute(id: id, kind: kind, endpoint: .hostPort(host: host, port: port), priority: priority)
    }

    /// The phone's stored routes for the user's Mac, as reported in
    /// `sealed_routes`: Tailscale first, then the LAN address and a previous one.
    private func pairedMacRoutes() throws -> [CmxAttachRoute] {
        [
            try route("lan", "100.122.231.74", priority: 10),
            try route("tailscale", "100.122.231.74", priority: 10, kind: .tailscale),
            try route("lan_2", "fd7a:115c:a1e0::f331:e74b", priority: 20),
            try route("lan_3", "192.168.1.103", priority: 30),
            try route("lan_previous_1", "192.168.1.139", priority: 40),
        ]
    }

    @Test func tailscaleOffAtHomePutsTheLANAddressFirst() async throws {
        let pinger = RecordingPinger(results: [
            "100.122.231.74": .timedOut,
            "fd7a:115c:a1e0::f331:e74b": .unreachable,
            "192.168.1.103": .reachable(latencyMilliseconds: 5),
            "192.168.1.139": .timedOut,
        ])
        let ranked = await CmxRouteReachabilityRanker(
            pinger: pinger,
            probeTimeoutNanoseconds: 5_000_000_000,
            graceNanoseconds: 50_000_000
        ).rank(try pairedMacRoutes())

        #expect(ranked.first?.id == "lan_3")
        // Nothing is dropped; the unknown ones keep their order, failures go last.
        #expect(ranked.map(\.id) == ["lan_3", "lan", "tailscale", "lan_previous_1", "lan_2"])
    }

    @Test func awayFromHomeWithTailscaleKeepsTheTailscaleAddressFirst() async throws {
        let pinger = RecordingPinger(results: [
            "100.122.231.74": .reachable(latencyMilliseconds: 40),
            "fd7a:115c:a1e0::f331:e74b": .reachable(latencyMilliseconds: 40),
            "192.168.1.103": .timedOut,
            "192.168.1.139": .timedOut,
        ])
        let started = ContinuousClock.now
        let ranked = await CmxRouteReachabilityRanker(
            pinger: pinger,
            probeTimeoutNanoseconds: 5_000_000_000
        ).rank(try pairedMacRoutes())

        #expect(ranked.map(\.id) == ["lan", "tailscale", "lan_2", "lan_3", "lan_previous_1"])
        // The first-priority route answered, so the dead LAN addresses are not waited for.
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func eachEndpointIsProbedOnce() async throws {
        let pinger = RecordingPinger(results: [
            "100.122.231.74": .reachable(latencyMilliseconds: 1),
        ])
        _ = await CmxRouteReachabilityRanker(pinger: pinger).rank(try pairedMacRoutes())

        let probed = await pinger.probedHosts()
        #expect(probed.filter { $0 == "100.122.231.74" }.count == 1)
    }

    @Test func nothingAnsweringKeepsThePriorityOrderAndStaysBounded() async throws {
        let pinger = RecordingPinger(results: [:], defaultResult: .timedOut)
        let started = ContinuousClock.now
        let routes = try pairedMacRoutes()
        let ranked = await CmxRouteReachabilityRanker(
            pinger: pinger,
            probeTimeoutNanoseconds: 200_000_000,
            graceNanoseconds: 50_000_000
        ).rank(routes)

        #expect(ranked.map(\.id) == routes.map(\.id))
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func aPingerThatIgnoresItsDeadlineCannotHoldTheDial() async throws {
        let pinger = RecordingPinger(results: [
            "192.168.1.103": .reachable(latencyMilliseconds: 1),
        ], defaultResult: .timedOut, sleepsPastDeadline: true)
        let started = ContinuousClock.now
        let ranked = await CmxRouteReachabilityRanker(
            pinger: pinger,
            probeTimeoutNanoseconds: 300_000_000,
            graceNanoseconds: 50_000_000
        ).rank(try pairedMacRoutes())

        #expect(ranked.first?.id == "lan_3")
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func aSingleEndpointIsNotProbed() async throws {
        let pinger = RecordingPinger(results: [:])
        let routes = [
            try route("lan", "192.168.1.103", priority: 10),
            try route("tailscale", "192.168.1.103", priority: 10, kind: .tailscale),
        ]
        #expect(!CmxRouteReachabilityRanker.canRank(routes))
        let ranked = await CmxRouteReachabilityRanker(pinger: pinger).rank(routes)

        #expect(ranked == routes)
        #expect(await pinger.probedHosts().isEmpty)
    }
}

/// Scripted pinger keyed by host. A timed-out probe takes its whole deadline;
/// with `sleepsPastDeadline` it ignores cancellation and the deadline, like a
/// wedged connect.
private actor RecordingPinger: CmxRoutePinging {
    private let results: [String: CmxRoutePingResult]
    private let defaultResult: CmxRoutePingResult
    private let sleepsPastDeadline: Bool
    private var probed: [String] = []

    init(
        results: [String: CmxRoutePingResult],
        defaultResult: CmxRoutePingResult = .unsupportedRoute,
        sleepsPastDeadline: Bool = false
    ) {
        self.results = results
        self.defaultResult = defaultResult
        self.sleepsPastDeadline = sleepsPastDeadline
    }

    func probedHosts() -> [String] { probed }

    nonisolated func ping(_ route: CmxAttachRoute, timeoutNanoseconds: UInt64) async -> CmxRoutePingResult {
        guard case let .hostPort(host, _) = route.endpoint else { return .unsupportedRoute }
        let result = await record(host)
        if result == .timedOut {
            if sleepsPastDeadline {
                let until = ContinuousClock.now + .seconds(10)
                while ContinuousClock.now < until {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            } else {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            }
        }
        return result
    }

    private func record(_ host: String) -> CmxRoutePingResult {
        probed.append(host)
        return results[host] ?? defaultResult
    }
}
