import Testing
@testable import CMUXMobileCore

@Suite struct CmxSealedRoutesTests {
    private func route(
        _ id: String,
        _ kind: CmxAttachTransportKind,
        _ host: String,
        priority: Int = 10
    ) throws -> CmxAttachRoute {
        try CmxAttachRoute(id: id, kind: kind, endpoint: .hostPort(host: host, port: 58465), priority: priority)
    }

    @Test func buildsOrderedLanRoutesAndDropsLoopbackAndDuplicates() throws {
        let routes = CmxSealedRoutes.routes(for: [
            CmxManualPairingEntry(host: "100.64.0.5", port: 58465),
            CmxManualPairingEntry(host: "127.0.0.1", port: 58465),
            CmxManualPairingEntry(host: "192.168.1.103", port: 58465),
            CmxManualPairingEntry(host: "100.64.0.5", port: 58465),
        ])
        #expect(routes == [
            try route("lan", .lan, "100.64.0.5", priority: 10),
            try route("lan_2", .lan, "192.168.1.103", priority: 20),
        ])
    }

    @Test func capsTheNumberOfRoutes() {
        let endpoints = (1...40).map { CmxManualPairingEntry(host: "10.0.0.\($0)", port: 58465) }
        #expect(CmxSealedRoutes.routes(for: endpoints).count == CmxSealedRoutes.maximumCount)
    }

    @Test func addsASealedTwinAfterEachTailscaleRoute() throws {
        let tailscale = try route("tailscale", .tailscale, "100.64.0.5")
        let lan = try route("lan", .lan, "192.168.1.20", priority: 90)
        let result = CmxSealedRoutes.addingSealedTwins(to: [tailscale, lan])
        #expect(result == [
            tailscale,
            try route("lan_tailscale", .lan, "100.64.0.5"),
            lan,
        ])
    }

    @Test func skipsATwinWhenTheAddressIsAlreadySealed() throws {
        let tailscale = try route("tailscale", .tailscale, "100.64.0.5")
        let sealed = try route("lan", .lan, "100.64.0.5")
        #expect(CmxSealedRoutes.addingSealedTwins(to: [sealed, tailscale]) == [sealed, tailscale])
    }

    @Test func reportedRoutesComeFirstAndKeepThePreviousLanRouteAfterThem() throws {
        // The Mac at a cafe reports 10.0.0.7; home's 192.168.1.20 must survive
        // so a LAN-only phone can still reach the Mac once it is back home.
        let tailscale = try route("tailscale", .tailscale, "100.64.0.5")
        let home = try route("lan", .lan, "192.168.1.20")
        let reported = [try route("lan", .lan, "10.0.0.7")]
        #expect(CmxSealedRoutes.mergingReportedRoutes(reported, into: [tailscale, home]) == reported + [
            try route("lan_previous_1", .lan, "192.168.1.20", priority: 20),
            tailscale,
        ])
    }

    @Test func keepsOnlyTheMostRecentPreviousLanRoutes() throws {
        let stored = [
            try route("lan", .lan, "192.168.1.20", priority: 10),
            try route("lan_previous_1", .lan, "10.0.0.7", priority: 20),
            try route("lan_previous_2", .lan, "172.16.0.9", priority: 30),
        ]
        let reported = [try route("lan", .lan, "192.168.1.103")]
        #expect(CmxSealedRoutes.mergingReportedRoutes(reported, into: stored) == reported + [
            try route("lan_previous_1", .lan, "192.168.1.20", priority: 20),
            try route("lan_previous_2", .lan, "10.0.0.7", priority: 30),
        ])
    }

    @Test func aReportedAddressIsNotAlsoKeptAsPrevious() throws {
        let stored = [try route("lan", .lan, "192.168.1.103")]
        let reported = [try route("lan", .lan, "100.64.0.5"), try route("lan_2", .lan, "192.168.1.103", priority: 20)]
        #expect(CmxSealedRoutes.mergingReportedRoutes(reported, into: stored) == reported)
    }

    @Test func mergingTheSameReportAgainChangesNothing() throws {
        let stored = [try route("tailscale", .tailscale, "100.64.0.5"), try route("lan", .lan, "192.168.1.20")]
        let reported = [try route("lan", .lan, "192.168.1.103")]
        let once = CmxSealedRoutes.mergingReportedRoutes(reported, into: stored)
        #expect(CmxSealedRoutes.mergingReportedRoutes(reported, into: once) == once)
    }

    @Test func anOlderMacThatReportsNothingKeepsStoredRoutes() throws {
        let stored = [try route("lan", .lan, "192.168.1.20")]
        #expect(CmxSealedRoutes.mergingReportedRoutes([], into: stored) == stored)
    }
}
