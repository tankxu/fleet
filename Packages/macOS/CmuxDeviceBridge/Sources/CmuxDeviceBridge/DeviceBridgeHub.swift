import AppKit
import Combine
import Foundation

/// Everything Fleet asks of the device bridge: the saved devices, their bridges, adding
/// one from the local network, and a health check. One per app, on the main actor.
///
/// Adapted from RoamRun's AppCoordinator without what Fleet doesn't use: a `roamrun up`
/// in another process (here the app is the only owner, and the CLI asks it over the
/// socket), device control, over-the-air installs and login items.
@MainActor
public final class DeviceBridgeHub: ObservableObject {
    /// Where the engine keeps its state and how it names itself. Call once, before `init`.
    public static func configure(identifier: String, directory: URL) {
        AppID.bundle = identifier
        AppID.directory = directory
        AppID.ownerExecutable = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? ""
    }

    /// Bumped whenever anything a caller can read changed.
    @Published public private(set) var revision = 0
    /// The activity log, newest last.
    @Published public private(set) var log: [DeviceBridgeLogLine] = []
    /// A bridge changed state (for notifications and Chief).
    public var onStateChange: ((DeviceBridgeDevice, DeviceBridgeState) -> Void)?
    /// Every log line, for the app's own debug log.
    public var onLog: ((String) -> Void)?

    private let store: ProfileStore
    private var profiles: [DeviceProfile] = []
    private var savedProfiles: [DeviceProfile] = []
    private var bridges: [UUID: ProxyBridge] = [:]
    private var memories: [UUID: DeviceMemory] = [:]
    private var observers: [UUID: AnyCancellable] = [:]
    private var lastStates: [UUID: DeviceBridgeState] = [:]
    private let capture = BonjourCapture()
    private let interfaceMonitor = InterfaceMonitor()
    private var tailscale = TailscaleClient.fromSettings()
    private var started = false
    private var wakeObserver: NSObjectProtocol?
    /// What the last discovery found, by instance name: `add` takes one of these.
    private var discovered: [String: CapturedService] = [:]
    private var advertUDIDs: [String: String] = [:]
    private var knownTypes: [String: String] = [:]

    private lazy var supervisor = BridgeSupervisor(
        all: { [unowned self] in Array(self.bridges.values) },
        wanted: { [unowned self] in self.wanted.contains($0.profile.id) && self.profile($0.profile.id) != nil },
        start: { [unowned self] list, reason in
            for bridge in list {
                self.autoStart(bridge.profile.id, reason)
            }
        }
    )

    /// Bridges left on, restored at launch and retried after errors.
    private var wanted: Set<UUID> {
        get {
            Set((AppID.settings?.array(forKey: "wasActiveIDs") as? [String] ?? []).compactMap(UUID.init))
        }
        set {
            AppID.settings?.set(newValue.map(\.uuidString).sorted(), forKey: "wasActiveIDs")
        }
    }

    public init() {
        store = ProfileStore()
        profiles = store.load()
        savedProfiles = profiles
        if store.unreadable {
            say("couldn't read \(AppID.directory.path)/profiles.json; not writing over it")
        } else if let copy = store.keptUnreadable {
            say("couldn't read some saved devices; kept the file as \(copy.path)")
        }
    }

    /// Installs the saved devices' bridges and restores the ones left on. Idempotent.
    public func start() {
        guard !started else { return }
        started = true
        capture.onLog = { [weak self] in self?.say($0) }
        for profile in profiles {
            capture.ownedHosts.insert(install(newBridge(profile)).spoofHost)
        }
        Task.detached { [weak self] in
            let killed = DNSServiceProxy.killOrphanedHelpers()
            guard killed > 0 else { return }
            await self?.say("stopped \(killed) leftover helper process(es)")
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.supervisor.woke() }
        }
        interfaceMonitor.onLost = { [weak self] in
            Task { @MainActor in
                self?.say("local IP lost; bridges paused until the network returns")
                self?.supervisor.lanAddressLost()
            }
        }
        interfaceMonitor.onChange = { [weak self] ip in
            Task { @MainActor in
                self?.say("local IP changed -> \(ip); restarting active bridges")
                self?.supervisor.lanAddressChanged()
            }
        }
        interfaceMonitor.start()
        for id in wanted {
            guard let profile = profile(id) else { continue }
            say("restoring bridge for \"\(profile.displayName)\"")
            autoStart(id, .restore)
        }
        supervisor.run()
        learnDeviceTypes()
    }

    /// Stops every bridge and helper; the ones left on come back at the next `start`.
    public func shutdown() {
        capture.stop()
        for bridge in bridges.values {
            bridge.stop()
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Reading

    public var devices: [DeviceBridgeDevice] {
        let entries = StatusFile.read()
        return profiles.map { summary($0, entry: entries[$0.id]) }
    }

    public func device(_ id: UUID) -> DeviceBridgeDevice? {
        profile(id).map { summary($0, entry: StatusFile.read()[$0.id]) }
    }

    /// The device a handle names: its id, its name (exact, else a unique prefix, any
    /// case), or its UDID (or a unique prefix of it). With one device, an empty handle names it.
    public func resolve(_ handle: String) -> Result<DeviceBridgeDevice, DeviceBridgeError> {
        let all = devices
        switch DeviceBridgeDevice.resolve(handle, in: all) {
        case .success(let device): return .success(device)
        case .failure(let error): return .failure(error)
        }
    }

    private func summary(_ p: DeviceProfile, entry: StatusFile.Entry?) -> DeviceBridgeDevice {
        let bridge = bridges[p.id]
        let status = bridge?.status ?? .off
        let network: DeviceNetwork? = bridge.flatMap { b in
            b.status == .ready ? b.network : b.pausedOnCellular ? .cellular : nil
        }
        var tunnelPorts: [UInt16] = []
        if case .active(_, let ports) = bridge?.state {
            tunnelPorts = ports
        }
        return DeviceBridgeDevice(
            id: p.id,
            name: p.displayName,
            udid: bridge?.udid ?? p.udid,
            kind: p.deviceType,
            address: p.providerIP,
            meshName: p.providerHostName,
            remotePairingPort: p.remotePairingPort,
            state: DeviceBridgeState(status),
            network: network?.rawValue,
            detail: entry?.detail ?? "",
            wanted: wanted.contains(p.id),
            tunnelPorts: tunnelPorts
        )
    }

    private func profile(_ id: UUID) -> DeviceProfile? {
        profiles.first { $0.id == id }
    }

    // MARK: - Bridging

    /// Starts the device's bridge and keeps it on (restored at launch, retried after errors).
    public func startBridge(_ id: UUID) {
        guard profile(id) != nil, let bridge = bridges[id] else { return }
        var ids = wanted
        ids.insert(id)
        wanted = ids
        bridge.requestStart(.manual)
        changed()
    }

    public func stopBridge(_ id: UUID) {
        bridges[id]?.stop()
        var ids = wanted
        ids.remove(id)
        wanted = ids
        changed()
    }

    /// Tears down and starts again every bridge that is on: the manual unstick.
    public func reconnectAll() {
        interfaceMonitor.resync()
        for id in wanted {
            bridges[id]?.stop()
            bridges[id]?.requestStart(.manual)
        }
    }

    private func autoStart(_ id: UUID, _ reason: StartReason) {
        guard let bridge = bridges[id] else { return }
        if StartPolicy.of(reason).restarts {
            bridge.stop()
        }
        bridge.requestStart(reason)
    }

    private func newBridge(_ profile: DeviceProfile) -> ProxyBridge {
        let memory = memories[profile.id] ?? DeviceMemory()
        memories[profile.id] = memory
        return ProxyBridge(profile: profile, memory: memory)
    }

    @discardableResult
    private func install(_ bridge: ProxyBridge) -> ProxyBridge {
        let id = bridge.profile.id
        bridge.onLog = { [weak self] in self?.say($0) }
        bridge.onUDID = { [weak self] udid in
            guard let self, let i = self.profiles.firstIndex(where: { $0.id == id }) else { return }
            if self.profiles[i].udid?.caseInsensitiveCompare(udid) == .orderedSame { return }
            self.profiles[i].udid = udid
            self.persist()
            self.learnDeviceTypes()
        }
        bridge.onResume = { [weak self] in
            self?.autoStart(id, .resume)
        }
        bridge.onProfileChange = { [weak self] moved in
            guard let self, let i = self.profiles.firstIndex(where: { $0.id == id }) else { return }
            self.profiles[i].providerIP = moved.providerIP
            self.profiles[i].remotePairingPort = moved.remotePairingPort
            self.profiles[i].providerHostName = moved.providerHostName
            self.persist()
        }
        bridges[id] = bridge
        observers[id] = bridge.objectWillChange.sink { [weak self] _ in
            // objectWillChange fires before the change: read the new state on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.bridgeChanged(id) }
            }
        }
        return bridge
    }

    private func bridgeChanged(_ id: UUID) {
        changed()
        guard let device = device(id) else { return }
        let old = lastStates[id] ?? .off
        guard device.state != old else { return }
        lastStates[id] = device.state
        onStateChange?(device, old)
    }

    private func changed() {
        revision &+= 1
    }

    // MARK: - Devices

    /// Removes the device and stops its bridge.
    public func remove(_ id: UUID) {
        if let bridge = bridges[id] {
            capture.ownedHosts.remove(bridge.spoofHost)
            bridge.stop()
        }
        bridges[id] = nil
        observers[id] = nil
        memories[id] = nil
        lastStates[id] = nil
        let name = profile(id)?.displayName ?? id.uuidString
        profiles.removeAll { $0.id == id }
        var ids = wanted
        ids.remove(id)
        wanted = ids
        persist()
        say("removed \"\(name)\"")
        changed()
    }

    public func rename(_ id: UUID, to newName: String) -> Result<DeviceBridgeDevice, DeviceBridgeError> {
        let name = newName.trimmingCharacters(in: .whitespaces)
        if let problem = store.known(with: profiles).nameProblem(name, except: id) {
            return .failure(.refused(problem))
        }
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return .failure(.notFound(id.uuidString)) }
        profiles[i].displayName = name
        persist()
        bridges[id]?.rename(name)
        changed()
        return device(id).map { .success($0) } ?? .failure(.notFound(name))
    }

    /// Looks for the device's RemotePairing port when the saved one stops answering;
    /// saves and rebuilds the bridge on the one it finds. Says what it found.
    public func findPort(_ id: UUID) async -> String {
        guard let saved = profile(id) else { return "No such device." }
        let host = saved.providerIP
        say("\"\(saved.displayName)\": scanning \(host) for its RemotePairing port")
        let found: UInt16
        switch await ReachabilityProbe.findRemotePairingPort(host: host, limit: .seconds(120)) {
        case .found(let port): found = port
        case .notFound: return "No port answered. Is the device on Wi‑Fi and unlocked?"
        case .timedOut: return "The scan timed out before every port was checked."
        }
        guard let now = profile(id), now.providerIP == host else {
            return "The device moved during the scan; nothing changed."
        }
        guard found != now.remotePairingPort else { return "Still on port \(found)." }
        let wasOn = bridges[id].map { $0.state != .off } ?? false
        var updated = now
        updated.remotePairingPort = found
        if let i = profiles.firstIndex(where: { $0.id == id }) {
            profiles[i] = updated
        }
        persist()
        bridges[id]?.stop()
        install(newBridge(updated))
        if wasOn {
            autoStart(id, .rescan)
        }
        say("\"\(now.displayName)\": RemotePairing port updated to \(found)")
        changed()
        return "Moved to port \(found)\(wasOn ? "; the bridge restarts on it" : "")."
    }

    // MARK: - Adding

    /// Watches the local network for paired devices for `seconds`, asks Tailscale for its
    /// peers, and says which peer each device is where its address settles it.
    public func discover(seconds: Double = 4) async -> DeviceBridgeDiscovery {
        capture.restart()
        let client = tailscale
        async let peersResult = Task.detached { Result { try client.listDevices() } }.value
        try? await Task.sleep(for: .seconds(seconds))
        await learnAdvertTypes()
        let services = Array(capture.services.values)
        capture.stop()
        let peers: [MeshDevice]
        var meshError: String?
        switch await peersResult {
        case .success(let list): peers = list
        case .failure(let error):
            peers = []
            meshError = error.localizedDescription
        }
        // One row per host: its adverts rotate, the newest is the one to save.
        var newest: [String: CapturedService] = [:]
        for service in services where newest[service.host].map({ $0.lastSeen < service.lastSeen }) ?? true {
            newest[service.host] = service
        }
        let unresolved = newest.values.filter { $0.hostIPs.isEmpty }.map(\.host)
        let resolved = await withTaskGroup(of: (String, [String]).self) { group in
            for host in unresolved {
                group.addTask { (host, await Self.ipv4(of: host)) }
            }
            var found: [String: [String]] = [:]
            for await (host, addresses) in group {
                found[host] = addresses
            }
            return found
        }
        discovered = Dictionary(newest.values.map { ($0.instanceName, $0) }, uniquingKeysWith: { a, _ in a })
        let savedUDIDs = Dictionary(profiles.compactMap { p in p.udid.map { ($0.uppercased(), p.displayName) } },
                                    uniquingKeysWith: { a, _ in a })
        let candidates = newest.values
            .sorted { $0.shortHost.localizedStandardCompare($1.shortHost) == .orderedAscending }
            .map { service -> DeviceBridgeCandidate in
                let udid = services.filter { $0.host == service.host }
                    .compactMap { advertUDIDs[$0.instanceName] }.first
                let addresses = service.hostIPs + (resolved[service.host] ?? [])
                let match = peers.reached(at: addresses)
                return DeviceBridgeCandidate(
                    instance: service.instanceName,
                    host: service.shortHost,
                    addresses: addresses,
                    port: service.port,
                    udid: udid,
                    kind: udid.flatMap { knownTypes[$0] }.flatMap { $0.isEmpty ? nil : $0 },
                    savedAs: udid.flatMap { savedUDIDs[$0] },
                    peer: match.map(DeviceBridgePeer.init)
                )
            }
        let peerRows = peers
            .sorted { a, b in
                (a.os.lowercased() == "ios" ? 0 : 1, a.online ? 0 : 1, a.name)
                    < (b.os.lowercased() == "ios" ? 0 : 1, b.online ? 0 : 1, b.name)
            }
            .map(DeviceBridgePeer.init)
        changed()
        return DeviceBridgeDiscovery(candidates: candidates, peers: peerRows, meshError: meshError)
    }

    /// Saves a device the last `discover` found. `peer` is a Tailscale peer (name, DNS name
    /// or address); `address` an address on another mesh VPN instead. Neither: the peer
    /// discovery matched. Starts its bridge unless `start` is false.
    public func add(instance: String, peer: String?, address: String?, name: String?,
                    start: Bool = true) async -> Result<DeviceBridgeDevice, DeviceBridgeError>
    {
        guard let captured = discovered[instance]
            ?? discovered.values.first(where: { $0.shortHost.caseInsensitiveCompare(instance) == .orderedSame })
        else {
            return .failure(.refused("No device \(instance) in the last scan. Scan again with the device on this Mac's Wi‑Fi."))
        }
        var provider = MeshProvider.tailscale
        var ip = ""
        var meshName = ""
        if let address = address?.trimmingCharacters(in: .whitespaces), !address.isEmpty {
            provider = .manual
            ip = address
            meshName = address
        } else {
            let client = tailscale
            let peers = (try? await Task.detached { try client.listDevices() }.value) ?? []
            let chosen: MeshDevice?
            if let peer = peer?.trimmingCharacters(in: .whitespaces), !peer.isEmpty {
                let lower = peer.lowercased()
                chosen = peers.first {
                    $0.name.lowercased() == lower || $0.dnsName.lowercased() == lower
                        || $0.dnsName.lowercased().hasPrefix(lower + ".") || $0.ips.contains(peer)
                }
                guard chosen != nil else { return .failure(.refused("No Tailscale peer named \(peer).")) }
            } else {
                chosen = peers.reached(at: captured.hostIPs + (await Self.ipv4(of: captured.host)))
                guard chosen != nil else {
                    return .failure(.refused("Couldn't tell which Tailscale peer \(captured.shortHost) is. Pass its Tailscale name with --tailscale."))
                }
            }
            guard let ipv4 = chosen?.ipv4 else { return .failure(.refused("That Tailscale peer has no IPv4 address.")) }
            ip = ipv4
            meshName = chosen?.name ?? ""
        }
        let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
        let displayName = trimmed.isEmpty ? profiles.uniqueName(captured.shortHost) : trimmed
        if let problem = store.known(with: profiles).nameProblem(displayName) {
            return .failure(.refused(problem))
        }
        let udid = advertUDIDs[captured.instanceName]
        if let same = profiles.first(where: { $0.providerIP == ip || $0.instanceName == captured.instanceName
                || (udid != nil && $0.udid?.caseInsensitiveCompare(udid!) == .orderedSame) })
        {
            return .failure(.refused("This device is already saved as “\(same.displayName)”."))
        }
        var profile = DeviceProfile(
            displayName: displayName,
            instanceName: captured.instanceName,
            serviceType: captured.serviceType,
            domain: captured.domain,
            remotePairingPort: captured.port,
            bonjourHost: captured.host,
            txt: captured.txt,
            providerID: provider.rawValue,
            providerHostName: meshName,
            providerIP: ip
        )
        profile.udid = udid
        profiles.append(profile)
        capture.ownedHosts.insert(install(newBridge(profile)).spoofHost)
        guard persist() else {
            remove(profile.id)
            return .failure(.refused("Couldn't save the device list in \(AppID.directory.path)."))
        }
        say("added \"\(displayName)\" -> \(ip)")
        learnDeviceTypes()
        if start {
            startBridge(profile.id)
        }
        changed()
        return device(profile.id).map { .success($0) } ?? .failure(.notFound(displayName))
    }

    /// Bonjour instance → UDID, from remotepairingd's own log of the adverts it resolved.
    private func learnAdvertTypes() async {
        let udids = await Task.detached {
            var byInstance: [String: String] = [:]
            for (instance, udid) in TunnelPortWatcher.recentAdverts(last: "15m") {
                if let udid {
                    byInstance[instance] = udid.uppercased()
                }
            }
            return byInstance
        }.value
        if udids.values.contains(where: { knownTypes[$0] == nil }) {
            knownTypes.merge(await Task.detached { Self.deviceTypes() }.value) { _, new in new }
            for udid in udids.values where knownTypes[udid] == nil {
                knownTypes[udid] = ""
            }
        }
        advertUDIDs = udids
        var filled = false
        for i in profiles.indices where profiles[i].udid == nil {
            if let udid = udids[profiles[i].instanceName] {
                profiles[i].udid = udid
                filled = true
            }
        }
        if filled {
            persist()
        }
    }

    /// iPhone, iPad, Vision Pro or Apple TV, from devicectl, for devices saved without it.
    private func learnDeviceTypes() {
        guard profiles.contains(where: { $0.udid != nil && $0.deviceType == nil }) else { return }
        Task {
            let types = await Task.detached { Self.deviceTypes() }.value
            var updated = false
            for i in profiles.indices where profiles[i].deviceType == nil {
                if let udid = profiles[i].udid, let type = types[udid.uppercased()] {
                    profiles[i].deviceType = type
                    updated = true
                }
            }
            if updated {
                persist()
                changed()
            }
        }
    }

    nonisolated private static func deviceTypes() -> [String: String] {
        guard let devices = Proc.devicectl(["list", "devices"], timeout: 30)?["devices"] as? [[String: Any]]
        else { return [:] }
        var types: [String: String] = [:]
        for d in devices {
            guard let h = d["hardwareProperties"] as? [String: Any], h["reality"] as? String == "physical",
                  let udid = h["udid"] as? String, let type = h["deviceType"] as? String else { continue }
            types[udid.uppercased()] = type
        }
        return types
    }

    /// A host's IPv4 addresses by the system's resolver (mDNS for `.local`), or none after
    /// `timeout`: a `.local` name nothing answers for can hold getaddrinfo for minutes. The
    /// lookup itself can't be cancelled; one that outlives the timeout finishes on its own thread.
    nonisolated static func ipv4(of host: String, timeout: TimeInterval = 1.5) async -> [String] {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<[String], Never>?
            init(_ continuation: CheckedContinuation<[String], Never>) { self.continuation = continuation }
            func resume(_ value: [String]) {
                let c: CheckedContinuation<[String], Never>? = lock.withLock {
                    defer { continuation = nil }
                    return continuation
                }
                c?.resume(returning: value)
            }
        }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            Thread.detachNewThread { once.resume(resolveIPv4(host)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume([]) }
        }
    }

    nonisolated private static func resolveIPv4(_ host: String) -> [String] {
        var hints = addrinfo()
        var list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        for info in sequence(first: first, next: { $0.pointee.ai_next }) {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count),
                           nil, 0, NI_NUMERICHOST) == 0
            {
                let address = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !found.contains(address) {
                    found.append(address)
                }
            }
        }
        return found
    }

    // MARK: - Health check

    /// What works and what doesn't, from this Mac to each device, in the order to fix it.
    public func doctor() async -> [DeviceBridgeCheck] {
        var checks: [DeviceBridgeCheck] = []
        let client = tailscale
        let profiles = profiles
        let entries = StatusFile.read()
        let mac = await Task.detached { () -> [DeviceBridgeCheck] in
            var out: [DeviceBridgeCheck] = []
            let devicectl = Proc.run("/usr/bin/xcrun", ["--find", "devicectl"], timeout: 20).status == 0
            out.append(.init(scope: "mac", result: devicectl ? .ok : .fail, message: "Xcode's devicectl is available",
                             fix: "Install Xcode and run it once (sudo xcode-select -s /Applications/Xcode.app)."))
            let lan = InterfaceMonitor.lanInterface
            let ip = InterfaceMonitor.currentIPv4()
            out.append(.init(scope: "mac", result: ip == nil ? .fail : .ok,
                             message: "LAN address (\(lan)): \(ip ?? "none")",
                             fix: "Connect \(lan) to the network: the bridge listens where Xcode looks for devices."))
            let admin = Proc.run("/usr/bin/id", ["-Gn"], timeout: 5).out.split(separator: " ")
                .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "admin" }
            out.append(.init(scope: "mac", result: admin ? .ok : .fail,
                             message: admin ? "This account can read remotepairingd's log" : "This account isn't an administrator",
                             fix: "The bridge reads remotepairingd's log with `log stream`, which macOS allows administrators only."))
            let orphans = DNSServiceProxy.orphanedHelperCount()
            out.append(.init(scope: "mac", result: orphans == 0 ? .ok : .warning,
                             message: orphans == 0 ? "No leftover helper processes" : "\(orphans) leftover helper process(es) from a crash",
                             fix: "Restart Fleet: it stops them at launch."))
            return out
        }.value
        checks += mac
        if LocalNetwork.denied {
            checks.append(.init(scope: "mac", result: .fail,
                                message: "macOS blocks Fleet's local network access",
                                fix: "System Settings › Privacy & Security › Local Network: turn Fleet on. Until then a device on this Wi‑Fi looks away, and its bridge doesn't stand aside."))
        }
        let peers: [MeshDevice]
        do {
            peers = try await Task.detached { try client.listDevices() }.value
            checks.append(.init(scope: "mac", result: .ok, message: "Tailscale is running (\(peers.count) peers)", fix: nil))
        } catch {
            checks.append(.init(scope: "mac", result: .fail, message: "Tailscale: \(error.localizedDescription)",
                                fix: "Install Tailscale on this Mac and sign in."))
            return checks
        }
        if profiles.isEmpty {
            checks.append(.init(scope: "mac", result: .fail, message: "No devices saved",
                                fix: "Add one: `fleet device scan` with the device on this Mac's Wi‑Fi, then `fleet device add`."))
        }
        for p in profiles {
            let scope = p.displayName
            let peer = peers.first { $0.ips.contains(p.providerIP) }
            if p.providerID == MeshProvider.tailscale.rawValue {
                if let peer {
                    checks.append(.init(scope: scope, result: peer.online ? .ok : .fail,
                                        message: "Tailscale peer \(peer.name) is \(peer.online ? "online" : "offline")",
                                        fix: "Open Tailscale on the device, turn it on, and keep the device unlocked on a Wi‑Fi."))
                    if peer.online {
                        checks.append(.init(scope: scope, result: peer.curAddr.isEmpty ? .warning : .ok,
                                            message: "Path: \(peer.pathDescription)", fix: nil))
                    }
                } else {
                    checks.append(.init(scope: scope, result: .fail,
                                        message: "No Tailscale peer has \(p.providerIP) any more",
                                        fix: "The device may have joined Tailscale again with a new address. Remove it and add it again."))
                }
            }
            let answers = await ReachabilityProbe.checkTCP(host: p.providerIP, port: p.remotePairingPort)
            checks.append(.init(scope: scope, result: answers ? .ok : .warning,
                                message: answers ? "RemotePairing answers on \(p.providerIP):\(p.remotePairingPort)"
                                    : "Nothing answers on \(p.providerIP):\(p.remotePairingPort)",
                                fix: "Unlock the device on a Wi‑Fi. If it restarted, its port changed: `fleet device find-port \(p.displayName)`."))
            let udid = entries[p.id]?.udid ?? p.udid
            checks.append(.init(scope: scope, result: udid == nil ? .warning : .ok,
                                message: udid.map { "UDID \($0)" } ?? "UDID not known yet",
                                fix: "Start its bridge once: it learns the UDID when Xcode first connects."))
            let state = bridges[p.id]?.status ?? .off
            let detail = entries[p.id]?.detail ?? ""
            checks.append(.init(scope: scope, result: state == .error ? .fail : .ok,
                                message: "Bridge: \(state.title)\(detail.isEmpty ? "" : " — \(detail)")",
                                fix: state == .error ? "`fleet device up \(p.displayName)` tries again." : nil))
        }
        return checks
    }

    // MARK: - Internals

    @discardableResult
    private func persist() -> Bool {
        guard let saved = store.save(base: savedProfiles, wanted: profiles) else {
            say("couldn't save the device list to \(AppID.directory.path)")
            return false
        }
        savedProfiles = saved
        if saved != profiles {
            profiles = saved
        }
        return true
    }

    private func say(_ message: String) {
        let line = DeviceBridgeLogLine(date: Date(), message: message)
        log.append(line)
        if log.count > 400 {
            log.removeFirst(log.count - 400)
        }
        onLog?(message)
    }
}
