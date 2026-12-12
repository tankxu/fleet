public import CryptoKit
public import Foundation

/// Host-side check of per-request device-pairing auth: signature, timestamp
/// freshness, and nonce replay.
///
/// The host loads every paired device's secret with ``replaceSecrets(_:)``
/// (and again after enroll or revoke), then calls
/// ``verify(_:method:now:)`` for each RPC. A nonce is remembered for twice the
/// timestamp tolerance, so a captured request cannot be replayed while its
/// timestamp would still be accepted.
public actor CmxDevicePairingVerifier {
    /// Why a request was refused.
    public enum Failure: Error, Equatable, Sendable {
        /// No paired device has this pairing id (never paired, or revoked).
        case unknownPairing
        /// The timestamp is outside ``CmxDevicePairingCrypto/requestTimestampTolerance``.
        case staleTimestamp
        /// The nonce was already used with this pairing.
        case replayedNonce
        /// The signature does not verify.
        case badSignature
    }

    private var secrets: [String: SymmetricKey] = [:]
    private var seenNonces: [String: [String: Int64]] = [:]
    private var lastPruneMillis: Int64 = 0
    private let toleranceMillis: Int64

    /// Creates an empty verifier.
    /// - Parameter tolerance: Allowed clock skew; defaults to
    ///   ``CmxDevicePairingCrypto/requestTimestampTolerance``.
    public init(tolerance: TimeInterval = CmxDevicePairingCrypto.requestTimestampTolerance) {
        toleranceMillis = Int64(tolerance * 1000)
    }

    /// Replaces the set of accepted pairings. Pairings no longer present stop
    /// verifying immediately.
    /// - Parameter secrets: Pairing secrets keyed by pairing id.
    public func replaceSecrets(_ secrets: [String: SymmetricKey]) {
        self.secrets = secrets
        seenNonces = seenNonces.filter { secrets[$0.key] != nil }
    }

    /// Verifies one request.
    /// - Parameters:
    ///   - auth: The request's auth object.
    ///   - frame: The request's JSON bytes exactly as received; the signature
    ///     covers all of them.
    ///   - now: The host's current time.
    /// - Returns: The authenticated pairing id.
    /// - Throws: ``Failure``.
    @discardableResult
    public func verify(
        _ auth: CmxDevicePairingRequestAuth,
        frame: Data,
        now: Date = Date()
    ) throws(Failure) -> String {
        guard let secret = secrets[auth.pairingID] else { throw .unknownPairing }
        let nowMillis = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        guard abs(nowMillis - auth.timestampMillis) <= toleranceMillis else { throw .staleTimestamp }
        guard CmxDevicePairingCrypto().isValidRequestFrame(frame, auth: auth, secret: secret) else {
            throw .badSignature
        }
        pruneNoncesIfNeeded(nowMillis: nowMillis)
        // Record only after the signature verifies, so unauthenticated
        // traffic cannot grow the cache.
        guard seenNonces[auth.pairingID]?[auth.nonce] == nil else { throw .replayedNonce }
        seenNonces[auth.pairingID, default: [:]][auth.nonce] = nowMillis
        return auth.pairingID
    }

    private func pruneNoncesIfNeeded(nowMillis: Int64) {
        guard nowMillis - lastPruneMillis >= 30_000 else { return }
        lastPruneMillis = nowMillis
        let cutoff = nowMillis - 2 * toleranceMillis
        for pairingID in Array(seenNonces.keys) {
            seenNonces[pairingID] = seenNonces[pairingID]?.filter { $0.value >= cutoff }
        }
    }
}
