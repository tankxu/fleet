import CMUXMobileCore
import CmuxFoundation
import CryptoKit
import Foundation
import OSLog

private let devicePairingLog = Logger(subsystem: "com.cmuxterm.app", category: "MobileDevicePairing")

/// Why an enrollment was refused.
enum MobileHostDevicePairingError: Error, Equatable {
    /// No live offer has this code id (never minted, already used, or expired).
    case unknownOffer
    /// The request's proof does not match the offer's key.
    case invalidProof
    /// The paired-device file could not be written.
    case persistenceFailed
}

/// The Mac side of Fleet's local device pairing: mints one-time QR offers,
/// enrolls devices that present them, persists paired devices, and verifies
/// every signed RPC.
///
/// This replaces cmux's Stack same-account gate. Nothing here touches the
/// network: offers live in memory, paired devices live in an owner-only JSON
/// file, and verification is a local HMAC check (see
/// ``CmxDevicePairingVerifier``).
actor MobileHostDevicePairingService {
    static let shared = MobileHostDevicePairingService(fileURL: defaultFileURL())

    /// How long a QR offer stays usable.
    static let offerTTL: TimeInterval = 600
    /// Cap on simultaneously live offers; the pairing window mints one per
    /// displayed QR, so this only bounds a runaway refresh loop.
    static let maximumLiveOffers = 16

    private struct LiveOffer {
        let offer: CmxPairingEnrollmentOffer
        let expiresAt: Date
    }

    private let fileURL: URL?
    private let verifier = CmxDevicePairingVerifier()
    private var devices: [MobileHostPairedDevice] = []
    private var didLoad = false
    private var offers: [String: LiveOffer] = [:]
    private var observers: [UUID: AsyncStream<[MobileHostPairedDevice]>.Continuation] = [:]

    /// - Parameter fileURL: Where paired devices persist; `nil` keeps them in
    ///   memory only (tests, and automated-test runs of the app).
    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    // MARK: - Offers

    /// Mints a fresh single-use offer for one pairing QR.
    func mintOffer(now: Date = Date()) -> CmxPairingEnrollmentOffer {
        pruneOffers(now: now)
        if offers.count >= Self.maximumLiveOffers,
           let oldest = offers.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            offers.removeValue(forKey: oldest)
        }
        let crypto = CmxDevicePairingCrypto()
        let codeID = CmxBase64URL().encode(crypto.randomBytes(count: 9))
        // Force-try is safe: both fields are generated in-spec right here.
        let offer = try! CmxPairingEnrollmentOffer(
            codeID: codeID,
            key: crypto.randomBytes(count: CmxPairingEnrollmentOffer.keyByteCount)
        )
        offers[codeID] = LiveOffer(offer: offer, expiresAt: now.addingTimeInterval(Self.offerTTL))
        return offer
    }

    /// Drops an offer that is no longer displayed (QR refreshed or closed).
    func discardOffer(codeID: String) {
        offers.removeValue(forKey: codeID)
    }

    // MARK: - Enrollment

    /// Enrolls the device presenting `request` and persists it.
    /// - Parameters:
    ///   - request: The `mobile.pairing.enroll` params.
    ///   - macDeviceID: This Mac's device id, echoed to the client.
    ///   - now: The current time.
    /// - Returns: The RPC result to send back.
    /// - Throws: ``MobileHostDevicePairingError``.
    func enroll(
        _ request: CmxPairingEnrollRequest,
        macDeviceID: String,
        now: Date = Date()
    ) async throws -> CmxPairingEnrollResponse {
        await loadIfNeeded()
        pruneOffers(now: now)
        guard let live = offers[request.codeID] else {
            throw MobileHostDevicePairingError.unknownOffer
        }
        let responder = CmxPairingEnrollmentResponder()
        // Check authenticity before consuming, so a forged request cannot
        // burn a QR that is still on screen.
        guard responder.isAuthentic(request, offer: live.offer) else {
            throw MobileHostDevicePairingError.invalidProof
        }
        offers.removeValue(forKey: request.codeID)
        let enrollment: CmxPairingEnrollmentResponder.Enrollment
        do {
            enrollment = try responder.enroll(request, offer: live.offer, macDeviceID: macDeviceID)
        } catch {
            throw MobileHostDevicePairingError.invalidProof
        }
        let device = MobileHostPairedDevice(
            pairingID: enrollment.response.pairingID,
            name: request.clientName,
            secret: CmxBase64URL().encode(enrollment.secret.withUnsafeBytes { Data($0) }),
            createdAt: now
        )
        var next = devices
        next.append(device)
        guard persist(next) else {
            throw MobileHostDevicePairingError.persistenceFailed
        }
        await apply(next)
        devicePairingLog.info("paired device enrolled id=\(device.pairingID, privacy: .public)")
        return enrollment.response
    }

    // MARK: - Verification

    /// Verifies one signed request against its frame bytes as received.
    /// - Returns: The authenticated pairing id.
    func verify(
        _ auth: CmxDevicePairingRequestAuth,
        frame: Data,
        now: Date = Date()
    ) async throws -> String {
        await loadIfNeeded()
        return try await verifier.verify(auth, frame: frame, now: now)
    }

    /// The local-channel key for a paired device or a live QR offer. Looking
    /// up an offer does not consume it; only enrollment does.
    func localChannelKey(for source: CmxLocalChannelKeySource, now: Date = Date()) async -> SymmetricKey? {
        await loadIfNeeded()
        switch source {
        case let .pairing(pairingID):
            guard let device = devices.first(where: { $0.pairingID == pairingID }),
                  let secret = CmxBase64URL().decode(device.secret),
                  secret.count == 32 else { return nil }
            return CmxLocalChannel.channelKey(pairingSecret: SymmetricKey(data: secret))
        case let .offer(codeID):
            pruneOffers(now: now)
            return offers[codeID].map { CmxLocalChannel.channelKey(offer: $0.offer) }
        }
    }

    // MARK: - Paired devices

    /// The currently paired devices, oldest first.
    func pairedDevices() async -> [MobileHostPairedDevice] {
        await loadIfNeeded()
        return devices
    }

    /// Snapshots of the paired-device list, starting with the current one.
    func deviceUpdates() async -> AsyncStream<[MobileHostPairedDevice]> {
        await loadIfNeeded()
        let id = UUID()
        let (stream, continuation) = AsyncStream<[MobileHostPairedDevice]>.makeStream()
        continuation.yield(devices)
        observers[id] = continuation
        continuation.onTermination = { _ in
            Task { await self.removeObserver(id) }
        }
        return stream
    }

    /// Unpairs a device. Its signatures stop verifying immediately.
    /// - Returns: Whether a device was removed.
    @discardableResult
    func revoke(pairingID: String) async -> Bool {
        await loadIfNeeded()
        let next = devices.filter { $0.pairingID != pairingID }
        guard next.count != devices.count else { return false }
        // Revocation must take effect even if the write fails; a failed write
        // only means the device reappears after relaunch, and is logged.
        if !persist(next) {
            devicePairingLog.error("paired device revoke not persisted id=\(pairingID, privacy: .public)")
        }
        await apply(next)
        return true
    }

    /// Renames a paired device in the Mac's list.
    func rename(pairingID: String, to name: String) async {
        await loadIfNeeded()
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(CmxPairingEnrollRequest.maximumClientNameLength))
        guard !trimmed.isEmpty,
              let index = devices.firstIndex(where: { $0.pairingID == pairingID }) else { return }
        var next = devices
        next[index].name = trimmed
        _ = persist(next)
        await apply(next)
    }

    // MARK: - Storage

    private func loadIfNeeded() async {
        guard !didLoad else { return }
        didLoad = true
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let loaded = try? decoder.decode([MobileHostPairedDevice].self, from: data) else {
            devicePairingLog.error("paired device file unreadable; starting empty")
            return
        }
        await apply(loaded)
    }

    private func apply(_ next: [MobileHostPairedDevice]) async {
        devices = next
        var secrets: [String: SymmetricKey] = [:]
        for device in next {
            if let secret = CmxBase64URL().decode(device.secret), secret.count == 32 {
                secrets[device.pairingID] = SymmetricKey(data: secret)
            }
        }
        await verifier.replaceSecrets(secrets)
        for observer in observers.values {
            observer.yield(next)
        }
    }

    private func persist(_ next: [MobileHostPairedDevice]) -> Bool {
        guard let fileURL else { return true }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try encoder.encode(next).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            devicePairingLog.error("paired device file write failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func pruneOffers(now: Date) {
        offers = offers.filter { $0.value.expiresAt > now }
    }

    /// `~/Library/Application Support/<fleet state dir>/mobile-paired-devices-<bundle id>.json`,
    /// per bundle id so tagged dev builds never share pairings with the
    /// installed app. `nil` under automated tests.
    static func defaultFileURL(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isRunningUnderAutomatedTests: Bool = SessionRestorePolicy.isRunningUnderAutomatedTests()
    ) -> URL? {
        guard !isRunningUnderAutomatedTests,
              let appSupport = FileManager.default.urls(
                  for: .applicationSupportDirectory,
                  in: .userDomainMask
              ).first else { return nil }
        let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBundleID = bundleID?.isEmpty == false ? bundleID! : "com.tankxu.fleet"
        let safeBundleID = resolvedBundleID.replacingOccurrences(
            of: "[^A-Za-z0-9._-]",
            with: "_",
            options: .regularExpression
        )
        return appSupport
            .appendingPathComponent(FleetAppIdentity.stateDirectoryName, isDirectory: true)
            .appendingPathComponent("mobile-paired-devices-\(safeBundleID).json", isDirectory: false)
    }
}
