public import CMUXMobileCore
public import CmuxMobileTransport
import Darwin
public import Foundation
public import Observation
import OSLog
import Synchronization

private let tailnetLog = Logger(subsystem: "dev.cmux.mobile", category: "embedded-tailnet")

/// The phone's own Tailscale node, inside the app (libtailscale with
/// userspace networking). It joins the user's tailnet without the system VPN,
/// so the app reaches a Mac's 100.x address while the Tailscale app is off.
///
/// Turned on in Settings; the choice and the node's keys persist, so after the
/// first login it comes back by itself on every launch. Fleet dials a Mac's
/// Tailscale addresses through it while it runs (``transport(host:port:)``).
@MainActor
@Observable
public final class EmbeddedTailnet: CmxTailnetDialing, CmxTailnetDatagramDialing {
    public enum Phase: Equatable, Sendable {
        case off
        case starting
        /// Waiting for the user to approve this node at `url`.
        case needsLogin(URL)
        case running
        case failed(String)
    }

    public private(set) var phase: Phase = .off
    public private(set) var addresses: [String] = []
    public private(set) var dnsName: String?
    public private(set) var tailnetName: String?
    /// From starting the node to `Running`, for the last start.
    public private(set) var joinDuration: Duration?
    /// From returning to the foreground to the next connection through the node.
    public private(set) var lastForegroundDialDuration: Duration?
    /// The latest dial through the node.
    public private(set) var lastDial: String?

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? start() : stop()
        }
    }

    /// The machine name the node asks for; the tailnet may add a suffix.
    public nonisolated static let hostname = "fleet-iphone"
    nonisolated static let enabledKey = "fleet.mobile.embeddedTailnet.enabled"

    @ObservationIgnored private let directory: URL
    /// The running node, read by dials from any thread.
    @ObservationIgnored private let live = Mutex<TailnetNode?>(nil)
    @ObservationIgnored private let foregroundedAt = Mutex<ContinuousClock.Instant?>(nil)
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// One pipe for the process: a stopped node's Go side may still write to it.
    private static let logPipe = try? TailnetLogPipe()

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EmbeddedTailnet", isDirectory: true)
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if isEnabled { start() }
    }

    /// Starts the node (idempotent).
    public func start() {
        guard pollTask == nil else { return }
        phase = .starting
        joinDuration = nil
        let directory = directory
        pollTask = Task { [weak self] in
            let began = ContinuousClock.now
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                // The node's private key must not reach a backup restored onto another phone.
                var excluded = URLResourceValues()
                excluded.isExcludedFromBackup = true
                var backupScoped = directory
                try backupScoped.setResourceValues(excluded)
                let logDescriptor = Self.logPipe?.writeDescriptor ?? -1
                let node = try await Task.detached {
                    let node = try TailnetNode(directory: directory, hostname: Self.hostname,
                                               logDescriptor: logDescriptor)
                    try node.start()
                    return node
                }.value
                tailnetLog.info("embedded tailnet node started")
                await self?.poll(node, began: began)
            } catch {
                tailnetLog.error("embedded tailnet start failed: \(String(describing: error), privacy: .public)")
                self?.phase = .failed(String(describing: error))
                self?.pollTask = nil
            }
        }
    }

    /// Stops the node; its keys stay, so turning it back on needs no new login.
    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        let node = live.withLock { node in
            defer { node = nil }
            return node
        }
        phase = .off
        addresses = []
        Task.detached { node?.close() }
    }

    /// Records the return to the foreground: the next dial reports how long
    /// the node took to carry a connection again after the app was suspended.
    public func noteForeground() {
        foregroundedAt.withLock { $0 = .now }
    }

    // MARK: CmxTailnetDialing

    public nonisolated func transport(host: String, port: Int) async -> (any CmxByteTransport)? {
        guard let node = live.withLock({ $0 }) else { return nil }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]:\(port)" : "\(host):\(port)"
        let began = ContinuousClock.now
        do {
            let descriptor = try await Task.detached { try node.dial(address) }.value
            let elapsed = ContinuousClock.now - began
            let sinceForeground = foregroundedAt.withLock { at in
                defer { at = nil }
                return at.map { ContinuousClock.now - $0 }
            }
            tailnetLog.info("embedded tailnet dialed \(address, privacy: .public) in \(elapsed, privacy: .public); since foreground \(String(describing: sinceForeground), privacy: .public)")
            await MainActor.run {
                self.lastDial = "\(address) · \(elapsed.formatted(.units(allowed: [.milliseconds])))"
                if let sinceForeground { self.lastForegroundDialDuration = sinceForeground }
            }
            return CmxFileDescriptorByteTransport(descriptor: descriptor)
        } catch {
            tailnetLog.error("embedded tailnet dial \(address, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            await MainActor.run { self.lastDial = "\(address) · \(String(describing: error))" }
            return nil
        }
    }

    // MARK: CmxTailnetDatagramDialing

    public nonisolated func datagramSocket(host: String, port: Int) async -> Int32? {
        guard let node = live.withLock({ $0 }) else { return nil }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]:\(port)" : "\(host):\(port)"
        do {
            return try await Task.detached { try node.dialUDP(address) }.value
        } catch {
            tailnetLog.error("embedded tailnet UDP dial \(address, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Status

    private func poll(_ node: TailnetNode, began: ContinuousClock.Instant) async {
        while !Task.isCancelled {
            if let status = try? await Task.detached(operation: { try node.status() }).value {
                apply(status, node: node, began: began)
            }
            let interval: Duration = phase == .running ? .seconds(5) : .milliseconds(400)
            try? await Task.sleep(for: interval)
        }
    }

    private func apply(_ status: TailnetNodeStatus, node: TailnetNode, began: ContinuousClock.Instant) {
        addresses = status.addresses
        dnsName = status.dnsName
        tailnetName = status.tailnetName
        switch status.backendState {
        case "Running":
            if phase != .running {
                joinDuration = ContinuousClock.now - began
                tailnetLog.info("embedded tailnet running after \(self.joinDuration!, privacy: .public): \(status.addresses, privacy: .public)")
            }
            live.withLock { $0 = node }
            phase = .running
        case "NeedsLogin", "NeedsMachineAuth":
            live.withLock { $0 = nil }
            if let url = status.authURL { phase = .needsLogin(url) }
        default:
            live.withLock { $0 = nil }
            if case .needsLogin = phase { return }
            phase = .starting
        }
    }
}

/// Forwards tsnet's log to the unified log (category `embedded-tailnet`). Never closed.
private final class TailnetLogPipe: Sendable {
    let writeDescriptor: Int32
    private let readDescriptor: Int32

    init() throws {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw TailnetNodeError.call("pipe", String(cString: strerror(errno))) }
        readDescriptor = fds[0]
        writeDescriptor = fds[1]
        let reader = readDescriptor
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            var pending = Data()
            while true {
                let count = read(reader, &buffer, buffer.count)
                guard count > 0 else { break }
                pending.append(contentsOf: buffer[0..<count])
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    tailnetLog.debug("tsnet: \(line, privacy: .public)")
                }
            }
        }
    }
}
