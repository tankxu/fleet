import Foundation

/// Publishes a fake `_remotepairing._tcp` announcement by spawning
/// `/usr/bin/dns-sd -P`. The registration lives in the child process: as long
/// as it runs, mDNSResponder announces the service on the LAN, pointing the
/// SRV target at *this Mac's* IP so remotepairingd connects to our local relay.
///
///   dns-sd -i <interface> -P <name> <type> <domain> <port> <host> <ip> [k=v ...]
/// On the interface that holds `ip` only: announced on every interface, remotepairingd also
/// tries the address by way of the others (a VM's bridge), where nothing answers, and the
/// control channel it rebuilds every ~42 s stays down until the record is announced again.
/// Used from the main actor; its termination handlers and renew wait hop back there.
final class DNSServiceProxy: @unchecked Sendable {
    private var process: Process?
    private var lastArgs: [String] = []
    private var renewToken: UUID?
    /// The registration stop() ended, until it has exited.
    private var stopping: Process?

    /// A quick stop → start must let the old registration go first, or mDNSResponder
    /// may rename the new one, and two would answer for the device. False when the
    /// old one couldn't be confirmed gone: then nothing new may be registered.
    @MainActor func previousExited() async -> Bool {
        guard let old = stopping else { return true }
        guard await Proc.ensureGone(old) else { return false }
        if stopping === old {
            stopping = nil
        }
        return true
    }

    /// `dns-sd -P` died on its own (not via stop()/renew()): the record is gone.
    /// -1: a renew couldn't replace it (the old one didn't stop, or the new one didn't launch).
    var onExit: ((Int32) -> Void)?

    /// - Parameters:
    ///   - instanceName: captured service instance name (republished verbatim)
    ///   - port: local relay port advertised in the fake SRV record
    ///   - host: spoof hostname ending in `.local` (its A record becomes `ip`)
    ///   - ip: this Mac's address on the LAN interface (e.g. en0 IPv4)
    ///   - txt: captured TXT entries republished verbatim
    func register(instanceName: String, serviceType: String, domain: String,
                  port: UInt16, host: String, ip: String,
                  txt: [String: String]) throws
    {
        let args = Self.arguments(instanceName: instanceName, serviceType: serviceType, domain: domain, port: port,
                                  host: host, ip: ip, txt: txt, interfaces: InterfaceMonitor.ipv4Addresses())
        lastArgs = args
        guard spawn(args) else { throw CocoaError(
            .executableLoad,
            userInfo: [NSLocalizedDescriptionKey: "dns-sd -P failed to launch"]
        ) }
    }

    /// For a record that stands in for another Mac: on the one interface that holds `ip`, or not at all.
    func registerOnItsInterface(instanceName: String, serviceType: String, domain: String,
                                port: UInt16, host: String, ip: String, txt: [String: String]) throws
    {
        guard let args = Self.argumentsOnItsInterface(
            instanceName: instanceName,
            serviceType: serviceType,
            domain: domain,
            port: port,
            host: host,
            ip: ip,
            txt: txt,
            interfaces: InterfaceMonitor.ipv4Addresses()
        ) else {
            throw CocoaError(
                .featureUnsupported,
                userInfo: [NSLocalizedDescriptionKey: "no interface of this Mac has the address \(ip)"]
            )
        }
        lastArgs = args
        guard spawn(args) else { throw CocoaError(
            .executableLoad,
            userInfo: [NSLocalizedDescriptionKey: "dns-sd -P failed to launch"]
        ) }
    }

    /// nil where `arguments` would announce on every interface.
    static func argumentsOnItsInterface(
        instanceName: String,
        serviceType: String,
        domain: String,
        port: UInt16,
        host: String,
        ip: String,
        txt: [String: String],
        interfaces: [String: String]
    ) -> [String]? {
        let args = arguments(
            instanceName: instanceName,
            serviceType: serviceType,
            domain: domain,
            port: port,
            host: host,
            ip: ip,
            txt: txt,
            interfaces: interfaces
        )
        return args.first == "-i" ? args : nil
    }

    /// `interfaces`: each interface's IPv4 address. With none holding `ip`, every interface, as dns-sd does by itself.
    static func arguments(
        instanceName: String,
        serviceType: String,
        domain: String,
        port: UInt16,
        host: String,
        ip: String,
        txt: [String: String],
        interfaces: [String: String]
    ) -> [String] {
        let on = interfaces.filter {
            $0.value == ip
        }
        .keys
        .sorted()
        .first
        .map {
            ["-i", $0]
        } ?? []
        return on + ["-P", instanceName, serviceType, domain, String(port), host, ip] + txt.map {
            "\($0.key)=\($0.value)"
        }
    }

    @discardableResult
    private func spawn(_ args: [String]) -> Bool {
        let task = Proc.tied("/usr/bin/dns-sd", args)
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let me = Weak(self)
        task.terminationHandler = { t in
            DispatchQueue.main.async {
                guard let self = me.value, self.process === t else { return }
                self.process = nil
                self.onExit?(t.terminationStatus)
            }
        }
        guard (try? task.run()) != nil else { return false }
        process = task
        return true
    }

    func stop() {
        renewToken = nil // a renew waiting to respawn must not bring the record back
        process?.terminate()
        if let p = process {
            stopping = p
        }
        process = nil
    }

    /// Withdraw and re-announce the same record. remotepairingd won't
    /// re-discover a record that simply stays up after it gave up on a
    /// control channel (e.g. the iPhone switched networks); a fresh
    /// announcement is the only nudge it listens to.
    func renew() {
        // A renew already waiting for the old process to go will bring the record back.
        guard !lastArgs.isEmpty, !(renewToken != nil && process == nil) else { return }
        let old = process
        process = nil
        old?.terminate()
        if let old {
            stopping = old
        } // a start right after must wait for it too
        let token = UUID()
        renewToken = token
        // Let the old registration go first, or mDNSResponder may rename ours; a stop()
        // meanwhile cancels the respawn. One that can't be confirmed gone isn't joined
        // by a second: the bridge fails and retries later.
        let me = Weak(self)
        Task { @MainActor in
            var gone = true
            if let old {
                gone = await Proc.ensureGone(old)
            }
            guard let self = me.value, self.renewToken == token, self.process == nil else { return }
            self.renewToken = nil
            if gone, let old, self.stopping === old {
                self.stopping = nil
            }
            if !gone || !self.spawn(self.lastArgs) {
                self.onExit?(-1)
            }
        }
    }

    /// Kill helper processes left behind by a crashed/killed previous launch:
    /// `dns-sd -P` proxy registrations (matched by our spoof-host marker) and
    /// `log stream` watchers for the tunnel endpoint.
    @discardableResult
    static func killOrphanedHelpers(onLog: ((String) -> Void)? = nil) -> Int {
        var killed = 0
        for pid in orphanedHelpers() where kill(pid, SIGTERM) == 0 {
            killed += 1
            onLog?("Killed leftover helper process (pid \(pid))")
        }
        return killed
    }

    /// PIDs of our helper processes whose parent died (re-parented to
    /// launchd). Helpers of a live `roamrun up` or app instance don't count.
    private static func orphanedHelpers() -> [Int32] {
        orphans(fromPS: Proc.run("/bin/ps", ["-axo", "pid=,ppid=,command="]).out)
    }

    /// From `ps -axo pid=,ppid=,command=`: only processes that are unmistakably
    /// ours (our host marker / our exact log predicate) — never a user's own
    /// dns-sd or log session — whose parent died (re-parented to launchd).
    static func orphans(fromPS out: String) -> [Int32] {
        out.split(separator: "\n").compactMap { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            let isProxy = l.contains("dns-sd") && l.contains("-P") && l.contains("." + AppID.spoofDomain)
            let isLogWatch = l.contains("log stream") && l.contains("Got tunnel endpoint") && l
                .contains("Resolved bonjour advert")
            guard isProxy || isLogWatch else { return nil }
            let parts = l.split(whereSeparator: {
                $0 == " "
            })
            guard parts.count > 2, let pid = Int32(parts[0]), parts[1] == "1" else { return nil }
            return pid
        }
    }

    /// Leftover helpers without killing them (for `roamrun doctor`).
    static func orphanedHelperCount() -> Int {
        orphanedHelpers().count
    }
}

extension DNSServiceProxy: BonjourRecord {}
