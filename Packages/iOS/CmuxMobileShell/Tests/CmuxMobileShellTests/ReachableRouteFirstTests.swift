import CMUXMobileCore
import CmuxMobileRPC
import Foundation
import Testing
@testable import CmuxMobileShell

/// A paired Mac reports its Tailscale address ahead of its LAN address, and
/// both reach the phone as sealed `lan` routes. On a phone with Tailscale off
/// the Tailscale address black-holes: the TCP connect neither succeeds nor
/// fails until the 15 s connect timeout, which is also the whole visible
/// reconnect window. Dialing routes strictly by priority therefore never
/// reached the LAN address, and the app sat on an empty workspace list even
/// though the Mac was one hop away. The phone must try the route that answers.
@MainActor
extension ReconnectRouteSelectionTests {
    private static let tailscaleHost = "100.122.231.74"
    private static let lanHost = "192.168.1.103"

    private func sealedRoute(id: String, host: String, port: Int, priority: Int) throws -> CmxAttachRoute {
        try CmxAttachRoute(
            id: id,
            kind: .lan,
            endpoint: .hostPort(host: host, port: port),
            priority: priority
        )
    }

    @Test func reconnectDialsTheAnsweringLANAddressBeforeABlackHoledTailscaleAddress() async throws {
        let clock = TestClock()
        let router = LivenessHostRouter()
        let box = TransportBox()
        // Port 51000 is the Tailscale address: its connect parks until released.
        let factory = RouteRecordingTransportFactory(
            router: router,
            box: box,
            failingPorts: [51000],
            holdFirstFailingPort: 51000
        )
        defer { factory.releaseHeldConnect() }
        var runtime = LivenessTestRuntime(
            transportFactory: factory,
            now: { clock.now },
            supportedRouteKinds: [.lan]
        )
        runtime.reconnectAttemptDeadlineNanoseconds = 10_000_000_000
        let pinger = ScriptedRoutePinger(results: [
            "\(Self.tailscaleHost):51000": .timedOut,
            "\(Self.lanHost):51001": .reachable(latencyMilliseconds: 4),
        ])
        let store = try await makeReconnectStore(
            routes: [
                try sealedRoute(id: "lan", host: Self.tailscaleHost, port: 51000, priority: 10),
                try sealedRoute(id: "lan_2", host: Self.lanHost, port: 51001, priority: 20),
            ],
            runtime: runtime,
            routePinger: pinger,
            restoringDeadlineSeconds: 10
        )

        let connected = await store.reconnectActiveMacIfAvailable(stackUserID: "user-1")

        #expect(connected)
        #expect(store.connectionState == .connected)
        #expect(store.activeRoute?.id == "lan_2")
        #expect(factory.attemptedPorts().first == 51001)
    }

    @Test func scannedCodeDialsTheAnsweringRouteBeforeABlackHoledOne() async throws {
        let clock = TestClock()
        let router = LivenessHostRouter()
        let box = TransportBox()
        let factory = RouteRecordingTransportFactory(
            router: router,
            box: box,
            failingPorts: [51000],
            holdFirstFailingPort: 51000
        )
        defer { factory.releaseHeldConnect() }
        var runtime = LivenessTestRuntime(
            transportFactory: factory,
            now: { clock.now },
            supportedRouteKinds: [.debugLoopback]
        )
        runtime.pairingRequestTimeoutNanoseconds = 10_000_000_000
        runtime.pairingAttemptTimeoutNanoseconds = 10_000_000_000
        let store = MobileShellComposite(
            runtime: runtime,
            isSignedIn: true,
            reachability: AlwaysOnlineReachability(),
            routePinger: ScriptedRoutePinger(results: [
                "127.0.0.1:51000": .timedOut,
                "127.0.0.1:51001": .reachable(latencyMilliseconds: 2),
            ]),
            pairingHintDefaults: UserDefaults(suiteName: "reachable-route-first-\(UUID().uuidString)")!
        )
        let ticket = try CmxAttachTicket(
            workspaceID: "live-workspace",
            terminalID: "live-terminal",
            macDeviceID: "test-mac",
            macDisplayName: "Test Mac",
            macPairingCompatibilityVersion: CmxMobileDefaults.pairingCompatibilityVersion,
            routes: [
                try CmxAttachRoute(
                    id: "tailscale-address",
                    kind: .debugLoopback,
                    endpoint: .hostPort(host: "127.0.0.1", port: 51000),
                    priority: 10
                ),
                try CmxAttachRoute(
                    id: "lan-address",
                    kind: .debugLoopback,
                    endpoint: .hostPort(host: "127.0.0.1", port: 51001),
                    priority: 20
                ),
            ],
            expiresAt: clock.now.addingTimeInterval(3600)
        )

        let result = await store.connectPairingURLResult(try attachURL(for: ticket))

        #expect(result == .connected)
        #expect(store.activeRoute?.id == "lan-address")
        #expect(factory.attemptedPorts().first == 51001)
    }

    func makeReconnectStore(
        routes: [CmxAttachRoute],
        runtime: any MobileSyncRuntime,
        routePinger: any CmxRoutePinging,
        restoringDeadlineSeconds: Double
    ) async throws -> MobileShellComposite {
        let (pairedStore, _) = try makePairedMacStore()
        try await pairedStore.upsert(
            macDeviceID: "test-mac",
            displayName: "Test Mac",
            routes: routes,
            markActive: true,
            stackUserID: "user-1",
            teamID: nil,
            now: Date()
        )
        let store = MobileShellComposite(
            runtime: runtime,
            isSignedIn: true,
            pairedMacStore: pairedStore,
            identityProvider: StaticIdentityProvider(userID: "user-1"),
            reachability: AlwaysOnlineReachability(),
            routePinger: routePinger,
            pairingHintDefaults: UserDefaults(suiteName: "reachable-route-first-\(UUID().uuidString)")!,
            hiddenMacStore: InMemoryPairedMacHiddenStore(),
            storedMacReconnectRestoringDeadlineSeconds: restoringDeadlineSeconds
        )
        await store.loadPairedMacs()
        return store
    }
}

/// Answers each `host:port` with a scripted probe result. A timed-out probe
/// takes its whole deadline, like a black-holed address.
struct ScriptedRoutePinger: CmxRoutePinging {
    let results: [String: CmxRoutePingResult]

    func ping(_ route: CmxAttachRoute, timeoutNanoseconds: UInt64) async -> CmxRoutePingResult {
        guard case let .hostPort(host, port) = route.endpoint,
              let result = results["\(host):\(port)"] else {
            return .unsupportedRoute
        }
        if result == .timedOut {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
        }
        return result
    }
}
