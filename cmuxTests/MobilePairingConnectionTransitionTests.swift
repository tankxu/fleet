import CMUXMobileCore
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor
@Suite("Mobile pairing connection transition")
struct MobilePairingConnectionTransitionTests {
    private func makeReady() -> MobilePairingModel.Ready {
        MobilePairingModel.Ready(
            attachURL: "fleet-ios://attach?v=2&r=100.64.0.1:7777",
            tailscaleLines: ["100.64.0.1:7777"],
            manualEntry: CmxManualPairingEntry(host: "100.64.0.1", port: 7777)
        )
    }

    @Test("A phone attaching above the baseline flips a displayed ticket to connected")
    func readyFlipsToConnectedOnAttach() {
        let ready = makeReady()
        let next = MobilePairingModel.connectionTransition(
            from: .ready(ready),
            activeConnectionCount: 1,
            baselineConnectionCount: 0
        )
        #expect(next == .connected(ready))
    }

    @Test("A ready ticket with no new connections stays in the waiting state")
    func readyStaysReadyWithoutConnections() {
        let ready = makeReady()
        let next = MobilePairingModel.connectionTransition(
            from: .ready(ready),
            activeConnectionCount: 0,
            baselineConnectionCount: 0
        )
        #expect(next == .ready(ready))
    }

    @Test("Pairing an additional device: an already-connected phone does not flip the new QR")
    func additionalDeviceStaysReadyUntilNewConnectionAboveBaseline() {
        let ready = makeReady()
        // One phone already attached when the QR is shown (baseline 1). The same
        // count must keep showing the QR so a second device can still pair.
        let stillWaiting = MobilePairingModel.connectionTransition(
            from: .ready(ready),
            activeConnectionCount: 1,
            baselineConnectionCount: 1
        )
        #expect(stillWaiting == .ready(ready))
        // A second device attaches (count rises above the baseline) -> connected.
        let connected = MobilePairingModel.connectionTransition(
            from: .ready(ready),
            activeConnectionCount: 2,
            baselineConnectionCount: 1
        )
        #expect(connected == .connected(ready))
    }

    @Test("Connected flips back to ready when the new connection drops to the baseline")
    func connectedFlipsBackToReadyWhenConnectionsDrop() {
        let ready = makeReady()
        let next = MobilePairingModel.connectionTransition(
            from: .connected(ready),
            activeConnectionCount: 1,
            baselineConnectionCount: 1
        )
        #expect(next == .ready(ready))
    }

    @Test("Connected stays connected while the new phone remains attached")
    func connectedStaysConnectedWithActiveConnections() {
        let ready = makeReady()
        let next = MobilePairingModel.connectionTransition(
            from: .connected(ready),
            activeConnectionCount: 2,
            baselineConnectionCount: 1
        )
        #expect(next == .connected(ready))
    }

    @Test("Preparing is unaffected by connection-count changes")
    func preparingIsUnaffected() {
        let next = MobilePairingModel.connectionTransition(
            from: .preparing,
            activeConnectionCount: 1,
            baselineConnectionCount: 0
        )
        #expect(next == .preparing)
    }

    @Test("Signed-out is unaffected by connection-count changes")
    func signedOutIsUnaffected() {
        let next = MobilePairingModel.connectionTransition(
            from: .signedOut,
            activeConnectionCount: 1,
            baselineConnectionCount: 0
        )
        #expect(next == .signedOut)
    }

    @Test("Tailscale is the only Mac pairing QR when Iroh is also available")
    func tailscaleRouteWinsWhenIrohIsAvailable() throws {
        let plan = try #require(MobilePairingModel.PairingRoutePlan.make(routes: [
            try irohRoute(),
            try tailscaleRoute()
        ]))

        #expect(plan.disclosureMode == .legacyPrivateNetworkCompatibility)
    }

    @Test("Tailscale remains usable when Iroh is unavailable")
    func tailscaleOnlyPlanRetainsReleasedClientSupport() throws {
        let plan = try #require(MobilePairingModel.PairingRoutePlan.make(routes: [
            try tailscaleRoute()
        ]))

        #expect(plan.disclosureMode == .legacyPrivateNetworkCompatibility)
    }

    @Test("Iroh alone does not produce a Mac pairing QR")
    func irohOnlyPlanIsUnavailable() throws {
        #expect(MobilePairingModel.PairingRoutePlan.make(routes: [
            try irohRoute()
        ]) == nil)
    }

    @Test("Loopback alone never produces a physical-device QR")
    func loopbackAloneIsUnavailable() throws {
        let loopback = try CmxAttachRoute(
            id: "debug",
            kind: .debugLoopback,
            endpoint: .hostPort(host: "127.0.0.1", port: 7777)
        )
        #expect(MobilePairingModel.PairingRoutePlan.make(routes: [loopback]) == nil)
    }

    @Test("A Mac without Tailscale still pairs LAN and WireGuard devices")
    func localNetworkEndpointsAloneProduceAPlan() throws {
        #expect(MobilePairingModel.PairingRoutePlan.make(
            routes: [],
            hasLocalNetworkEndpoints: true
        ) != nil)
        #expect(MobilePairingModel.PairingRoutePlan.make(
            routes: [],
            hasLocalNetworkEndpoints: false
        ) == nil)
    }

    @Test("Only RFC 1918 addresses count as local-network endpoints")
    func privateIPv4Classification() {
        for host in ["10.0.0.2", "172.16.0.1", "172.31.255.254", "192.168.1.20"] {
            #expect(MobileLocalNetworkAddresses.isPrivateIPv4(host), "\(host)")
        }
        for host in ["100.64.0.5", "172.32.0.1", "8.8.8.8", "127.0.0.1", "192.169.0.1", "fd00::1", "10.0.0"] {
            #expect(!MobileLocalNetworkAddresses.isPrivateIPv4(host), "\(host)")
        }
    }

    @Test("The Bonjour name is advertised only when it is a plain DNS label")
    func bonjourHostName() {
        #expect(MobileLocalNetworkAddresses.bonjourHost(localHostName: "MBP") == "MBP.local")
        #expect(MobileLocalNetworkAddresses.bonjourHost(localHostName: "Tanks-MacBook-Pro") == "Tanks-MacBook-Pro.local")
        for name in ["", "  ", "Tank's Mac", "mac.local", "名字", String(repeating: "a", count: 64)] {
            #expect(MobileLocalNetworkAddresses.bonjourHost(localHostName: name) == nil, "\(name)")
        }
    }

    @Test("Virtual machine bridges are not advertised as local-network endpoints")
    func virtualMachineInterfacesAreSkipped() {
        for name in ["bridge100", "bridge101", "vmnet1", "vmnet8", "vnic0"] {
            #expect(MobileLocalNetworkAddresses.isVirtualMachineInterface(name), "\(name)")
        }
        for name in ["en0", "en1", "bridge0", "utun4", "bridge"] {
            #expect(!MobileLocalNetworkAddresses.isVirtualMachineInterface(name), "\(name)")
        }
    }

    private func irohRoute() throws -> CmxAttachRoute {
        try CmxAttachRoute(
            id: "iroh",
            kind: .iroh,
            endpoint: .peer(
                identity: CmxIrohPeerIdentity(endpointID: String(repeating: "a", count: 64)),
                pathHints: []
            )
        )
    }

    private func tailscaleRoute() throws -> CmxAttachRoute {
        try CmxAttachRoute(
            id: "tailscale",
            kind: .tailscale,
            endpoint: .hostPort(host: "100.64.0.1", port: 7777)
        )
    }
}
