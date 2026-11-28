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

    @Test func reportedRoutesReplaceStaleLanRoutes() throws {
        let tailscale = try route("tailscale", .tailscale, "100.64.0.5")
        let stale = try route("lan", .lan, "192.168.1.20", priority: 90)
        let reported = [try route("lan", .lan, "192.168.1.103")]
        #expect(CmxSealedRoutes.replacingSealedRoutes(in: [tailscale, stale], with: reported)
            == reported + [tailscale])
    }

    @Test func anOlderMacThatReportsNothingKeepsStoredRoutes() throws {
        let stored = [try route("lan", .lan, "192.168.1.20")]
        #expect(CmxSealedRoutes.replacingSealedRoutes(in: stored, with: []) == stored)
    }
}
