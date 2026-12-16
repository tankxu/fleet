import CMUXMobileCore
import CmuxMobileRemoteDesktop
import CmuxMobileShell
import CmuxMobileShellUI
import CmuxMobileTailnet
import CmuxMobileTransport
import Foundation
import OSLog
import SwiftUI
import cmuxFeature
#if DEBUG
import CmuxIrohReleaseGateSupport
#endif

nonisolated private let cmuxAppConnectivityLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.cmuxterm.app",
    category: "connectivity"
)

@main
struct cmuxApp: App {
    @UIApplicationDelegateAdaptor(CmuxAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    /// The de-singletonized composition root: built once, injected down.
    @MainActor
    private static let root: AppCompositionRoot = {
        let reachability = ReachabilityService()
        let diagnosticLog = DiagnosticLog(
            buildStamp: AppCompositionRoot.diagnosticBuildStamp,
            role: .iosClient
        )
        let auth = MobileAuthComposition(
            reachability: reachability,
            diagnosticLog: diagnosticLog
        )
        let buildCompatibilityPolicy = MobileMacBuildCompatibilityPolicy.current(
            buildScope: MobileIOSBuildScope.current(),
            compatibleMacTags: Bundle.main.object(
                forInfoDictionaryKey: "CMUXCompatibleMacTags"
            ) as? String
        )
        let iroh = MobileIrohRuntimeComposition(
            apiBaseURL: auth.config.apiBaseURL,
            reachability: reachability,
            discoveryCompatibilityPolicy: buildCompatibilityPolicy,
            diagnosticLog: diagnosticLog
        )
        // Fleet runs no Iroh relay or trust broker: the phone reaches the Mac
        // only over LAN and Tailscale, so Iroh never starts or logs.
        iroh.disable()
        let connectivityInvalidationServiceURL = PresenceClient.resolvedServiceBaseURL()
        let connectivityInvalidationBaseURL = connectivityInvalidationServiceURL
            .flatMap { URL(string: $0) }
        if connectivityInvalidationBaseURL == nil {
            cmuxAppConnectivityLog.error(
                "Connectivity invalidation disabled: presence service URL unavailable"
            )
        }
        iroh.configure(
            auth: auth.coordinator,
            connectivityInvalidationBaseURL: connectivityInvalidationBaseURL
        )

        // `debugLoopback` (127.0.0.1) backs the UI-test mock Mac. Enable it on
        // the simulator and on DEBUG device builds so on-device XCUITests can
        // attach to an in-runner mock host; release device builds keep only
        // real transports.
        #if targetEnvironment(simulator) || DEBUG
        let supportedKinds: [CmxAttachTransportKind] = [.debugLoopback, .tailscale]
        #else
        let supportedKinds: [CmxAttachTransportKind] = [.tailscale]
        #endif
        let networkFactory = CmxNetworkByteTransportFactory(supportedKinds: supportedKinds)
        let fallbackRegistrations = supportedKinds.map { kind in
            CmxRouteTransportFactoryRegistration(kind: kind, factory: networkFactory)
        }
        // LAN and WireGuard routes run over Fleet's encrypted local channel,
        // keyed by the same Keychain pairing the RPC layer signs with.
        #if DEBUG && targetEnvironment(simulator)
        // Unsigned Simulator dev builds cannot write the Keychain.
        let devicePairingCredentials = SimulatorDevicePairingCredentialStore()
        #else
        let devicePairingCredentials = KeychainDevicePairingCredentialStore()
        #endif
        // Tailscale addresses go through the in-app node while it runs, so the
        // phone reaches the Mac without the system Tailscale VPN.
        let localChannelFactory = CmxLocalChannelByteTransportFactory(tailnet: Self.embeddedTailnet) { macDeviceID in
            await devicePairingCredentials.credential(forMacDeviceID: macDeviceID)
        }
        let registrations = [
            CmxRouteTransportFactoryRegistration(
                kind: .lan,
                factory: localChannelFactory
            ),
        ] + fallbackRegistrations
        let transportFactory: CmxRouteTransportFactory
        do {
            transportFactory = try CmxRouteTransportFactory(registrations)
        } catch {
            preconditionFailure("Invalid mobile transport registrations: \(error)")
        }

        let runtime = CMUXMobileRuntime(
            transportFactory: transportFactory,
            stackAccessTokenProvider: CMUXMobileRuntime.stackAccessTokenProvider(from: auth.coordinator),
            stackAccessTokenForStatusProvider: CMUXMobileRuntime.stackAccessTokenForStatusProvider(from: auth.coordinator),
            stackAccessTokenForceRefresher: CMUXMobileRuntime.stackAccessTokenForceRefresher(from: auth.coordinator),
            devicePairingCredentials: devicePairingCredentials,
            independentEventByteStreamProvider: { request in
                try await iroh.serverEventByteStream(for: request)
            },
            terminalLaneProvider: { request, surfaceID, cursor in
                guard let surfaceUUID = UUID(uuidString: surfaceID) else {
                    throw MobileIrohTerminalLaneError.invalidSurfaceID
                }
                return try await iroh.openTerminalLane(
                    for: request,
                    surfaceID: surfaceUUID,
                    cursor: cursor
                )
            },
            artifactLaneProvider: { request, resourceID, offset in
                try await iroh.openArtifactLane(
                    for: request,
                    resourceID: resourceID,
                    offset: offset
                )
            }
        )

        return AppCompositionRoot(
            runtime: runtime,
            auth: auth,
            iroh: iroh,
            buildCompatibilityPolicy: buildCompatibilityPolicy,
            reachability: reachability,
            diagnosticLog: diagnosticLog
        )
    }()

    /// The in-app Tailscale node (Settings → Tailscale), created before the transports that dial through it.
    static let embeddedTailnet = EmbeddedTailnet()

    init() {
        Self.root.pushCoordinator.configure(delegate: appDelegate)
        appDelegate.pushCoordinator = Self.root.pushCoordinator
        appDelegate.analytics = Self.root.analytics.emitter
    }

    var body: some Scene {
        WindowGroup {
            rootScene
                // `initial: true` so the cold-launch `.active` value (which
                // `onChange` otherwise skips) drives the first
                // `ios_session_started` + `ios_app_foregrounded`. Without it the
                // whole session funnel stays empty until the first
                // background-and-return.
                .onChange(of: scenePhase, initial: true) { _, newPhase in
                    if newPhase == .active { Self.embeddedTailnet.noteForeground() }
                    Self.root.handleScenePhase(newPhase)
                }
        }
    }

    @ViewBuilder
    private var rootScene: some View {
        Group {
            #if DEBUG
            MobileIrohReleaseGateScene(
                root: mobileRootScene,
                iroh: Self.root.iroh
            )
            #else
            mobileRootScene
            #endif
        }
        // No Networking (Iroh relay) settings page: Fleet runs no Iroh.
        .environment(\.embeddedTailnetSettings, AnyView(EmbeddedTailnetSettingsSection(tailnet: Self.embeddedTailnet)))
        // Remote desktop video dials tailnet addresses through the in-app node.
        .environment(\.remoteDesktopNetwork, RemoteDesktopNetwork(tailnet: Self.embeddedTailnet))
        .environment(
            \.dogfoodAttachPreparation,
            DogfoodAttachPreparation {
                await Self.root.iroh.prepareForConnection()
            }
        )
    }

    private var mobileRootScene: CMUXMobileRootScene {
        CMUXMobileRootScene(
            runtime: Self.root.runtime,
            auth: Self.root.auth,
            reachability: Self.root.reachability,
            analytics: Self.root.analytics.emitter,
            pushCoordinator: Self.root.pushCoordinator,
            displaySettings: Self.root.displaySettings,
            featureFlags: Self.root.featureFlags,
            connectionMethodStore: Self.root.connectionMethodStore,
            autoConnectMigrationStore: Self.root.autoConnectMigrationStore,
            onboardingStore: Self.root.onboardingStore,
            tailscaleStatusMonitor: Self.root.tailscaleStatusMonitor,
            personalIrohRouteCatalog: Self.root.iroh.routeCatalog,
            personalIrohDiscovery: Self.root.iroh,
            personalIrohForget: Self.root.iroh,
            buildCompatibilityPolicy: Self.root.buildCompatibilityPolicy,
            signOutHook: Self.root.signOutHook,
            diagnosticLog: Self.root.diagnosticLog
        )
    }
}
