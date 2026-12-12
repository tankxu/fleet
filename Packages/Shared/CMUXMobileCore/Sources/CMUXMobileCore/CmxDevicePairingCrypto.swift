public import CryptoKit
public import Foundation

/// The cryptographic core of Fleet's local device pairing, shared by the Mac
/// host and every client so both sides compute byte-identical values.
///
/// The protocol is transport-agnostic: it authenticates over plaintext TCP on
/// a LAN, a WireGuard tunnel, or Tailscale alike, and never sends a long-lived
/// secret over the wire. `docs/fleet-device-pairing.md` is the normative spec
/// for third-party clients; this type is its reference implementation.
///
/// **Enrollment** (once per device, driven by a QR the Mac displays):
/// 1. The QR carries a ``CmxPairingEnrollmentOffer`` (`codeID` + 32-byte `key`).
/// 2. The client generates an X25519 key pair and sends
///    `mobile.pairing.enroll { code_id, client_public_key, client_name, proof }`
///    where `proof` is ``enrollmentRequestProof(offer:clientPublicKey:)``.
/// 3. The Mac verifies the proof, consumes the offer, generates its own X25519
///    key pair and a pairing id, and answers `{ pairing_id, mac_public_key,
///    mac_device_id, proof }` with ``enrollmentResponseProof(offer:pairingID:macPublicKey:clientPublicKey:)``.
/// 4. Both sides derive the same 32-byte pairing secret with
///    ``pairingSecret(sharedSecret:offer:pairingID:)``: HKDF-SHA256 over the
///    X25519 shared secret, salted with the enrollment key.
///
/// **Every later request** carries a ``CmxDevicePairingRequestAuth`` (pairing
/// id, millisecond timestamp, fresh nonce) and is signed over its **entire
/// JSON frame**: the client serializes the request with
/// ``signaturePlaceholder(nonce:)`` in the `sig` field, HMACs those exact
/// bytes (``frameSignature(secret:unsignedFrame:)``), then swaps the
/// placeholder for the signature. The host swaps it back and checks
/// (``isValidRequestFrame(_:auth:secret:)``). Signing raw bytes covers method
/// and params without any JSON canonicalization.
///
/// ```swift
/// let frame = try credential.signedRequestFrame(["id": "1", "method": "workspace.list", "params": [:]])
/// ```
public struct CmxDevicePairingCrypto: Sendable {
    /// The unauthenticated RPC method a client calls to enroll.
    public static let enrollMethod = "mobile.pairing.enroll"
    /// How far a request timestamp may drift from the Mac's clock.
    public static let requestTimestampTolerance: TimeInterval = 300
    /// Byte length of a freshly generated request nonce.
    public static let nonceByteCount = 16

    private static let enrollRequestLabel = "fleet-enroll-v1/request"
    private static let enrollResponseLabel = "fleet-enroll-v1/response"
    private static let pairingSecretLabel = "fleet-pairing-v1"
    private static let requestLabel = "fleet-rpc-v2"

    /// Creates the stateless helper.
    public init() {}

    // MARK: - Enrollment

    /// The client's proof that it holds the QR's enrollment key, bound to its
    /// own public key so the proof cannot be replayed with a different key.
    /// - Parameters:
    ///   - offer: The enrollment offer from the QR.
    ///   - clientPublicKey: The client's raw 32-byte X25519 public key.
    /// - Returns: HMAC-SHA256(key, label ‖ code id ‖ client public key).
    public func enrollmentRequestProof(
        offer: CmxPairingEnrollmentOffer,
        clientPublicKey: Data
    ) -> Data {
        authenticationCode(
            key: SymmetricKey(data: offer.key),
            message: Self.enrollRequestMessage(offer: offer, clientPublicKey: clientPublicKey)
        )
    }

    /// Whether `proof` is a valid ``enrollmentRequestProof(offer:clientPublicKey:)``,
    /// compared in constant time.
    public func isValidEnrollmentRequestProof(
        _ proof: Data,
        offer: CmxPairingEnrollmentOffer,
        clientPublicKey: Data
    ) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: Self.enrollRequestMessage(offer: offer, clientPublicKey: clientPublicKey),
            using: SymmetricKey(data: offer.key)
        )
    }

    /// The Mac's proof that it holds the same enrollment key, binding the
    /// pairing id and both public keys so a man in the middle cannot splice in
    /// its own key.
    /// - Parameters:
    ///   - offer: The enrollment offer the Mac minted.
    ///   - pairingID: The pairing id the Mac assigned.
    ///   - macPublicKey: The Mac's raw 32-byte X25519 public key.
    ///   - clientPublicKey: The client's raw 32-byte X25519 public key.
    /// - Returns: HMAC-SHA256 over all four values.
    public func enrollmentResponseProof(
        offer: CmxPairingEnrollmentOffer,
        pairingID: String,
        macPublicKey: Data,
        clientPublicKey: Data
    ) -> Data {
        authenticationCode(
            key: SymmetricKey(data: offer.key),
            message: Self.enrollResponseMessage(
                offer: offer,
                pairingID: pairingID,
                macPublicKey: macPublicKey,
                clientPublicKey: clientPublicKey
            )
        )
    }

    /// Whether `proof` is a valid ``enrollmentResponseProof(offer:pairingID:macPublicKey:clientPublicKey:)``,
    /// compared in constant time.
    public func isValidEnrollmentResponseProof(
        _ proof: Data,
        offer: CmxPairingEnrollmentOffer,
        pairingID: String,
        macPublicKey: Data,
        clientPublicKey: Data
    ) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: Self.enrollResponseMessage(
                offer: offer,
                pairingID: pairingID,
                macPublicKey: macPublicKey,
                clientPublicKey: clientPublicKey
            ),
            using: SymmetricKey(data: offer.key)
        )
    }

    /// Derives the long-lived pairing secret both sides store.
    /// - Parameters:
    ///   - sharedSecret: The X25519 agreement between the two enrollment keys.
    ///   - offer: The enrollment offer; its key salts the derivation, so an
    ///     observer who somehow learned the agreement still lacks the secret.
    ///   - pairingID: The Mac-assigned pairing id, bound into the HKDF info.
    /// - Returns: A 32-byte symmetric key.
    public func pairingSecret(
        sharedSecret: SharedSecret,
        offer: CmxPairingEnrollmentOffer,
        pairingID: String
    ) -> SymmetricKey {
        sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: offer.key,
            sharedInfo: Data("\(Self.pairingSecretLabel)\n\(pairingID)".utf8),
            outputByteCount: 32
        )
    }

    // MARK: - Per-request authentication

    /// The `sig` value a frame carries while it is being signed.
    public static func signaturePlaceholder(nonce: String) -> String {
        "fleet-sig:" + nonce
    }

    /// HMAC-SHA256(secret, `"fleet-rpc-v2\n"` ‖ frame), where `unsignedFrame`
    /// is the request JSON exactly as sent except that `sig` holds
    /// ``signaturePlaceholder(nonce:)``.
    public func frameSignature(secret: SymmetricKey, unsignedFrame: Data) -> Data {
        var message = Data("\(Self.requestLabel)\n".utf8)
        message.append(unsignedFrame)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: secret))
    }

    /// Serializes and signs one request.
    /// - Parameters:
    ///   - request: The request object (`id`, `method`, `params`, and an
    ///     optional `auth` whose other members, such as `attach_token`, are kept).
    ///   - secret: The pairing secret.
    ///   - pairingID: The pairing id.
    ///   - now: The signing time.
    ///   - nonce: A fresh nonce, usually ``makeNonce()``.
    /// - Returns: The frame payload to send (JSON bytes, without the length prefix).
    public func signedRequestFrame(
        _ request: [String: Any],
        secret: SymmetricKey,
        pairingID: String,
        now: Date,
        nonce: String
    ) throws -> Data {
        var request = request
        var auth = request["auth"] as? [String: Any] ?? [:]
        let placeholder = Self.signaturePlaceholder(nonce: nonce)
        auth[CmxDevicePairingRequestAuth.pairingIDKey] = pairingID
        auth[CmxDevicePairingRequestAuth.timestampKey] = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        auth[CmxDevicePairingRequestAuth.nonceKey] = nonce
        auth[CmxDevicePairingRequestAuth.signatureKey] = placeholder
        request["auth"] = auth
        let unsigned = try JSONSerialization.data(withJSONObject: request)
        let signature = CmxBase64URL().encode(frameSignature(secret: secret, unsignedFrame: unsigned))
        guard let signed = Self.replacingSingleOccurrence(
            of: Data("\"\(placeholder)\"".utf8),
            with: Data("\"\(signature)\"".utf8),
            in: unsigned
        ) else {
            throw CmxDevicePairingError.malformedRequestAuth
        }
        return signed
    }

    /// Whether `frame` (the received JSON bytes) carries a valid signature for
    /// `auth`, compared in constant time. Timestamp freshness and nonce replay
    /// are the verifier's job.
    public func isValidRequestFrame(
        _ frame: Data,
        auth: CmxDevicePairingRequestAuth,
        secret: SymmetricKey
    ) -> Bool {
        let signature = CmxBase64URL().encode(auth.signature)
        guard let unsigned = Self.replacingSingleOccurrence(
            of: Data("\"\(signature)\"".utf8),
            with: Data("\"\(Self.signaturePlaceholder(nonce: auth.nonce))\"".utf8),
            in: frame
        ) else { return false }
        var message = Data("\(Self.requestLabel)\n".utf8)
        message.append(unsigned)
        return HMAC<SHA256>.isValidAuthenticationCode(auth.signature, authenticating: message, using: secret)
    }

    /// `data` with its only occurrence of `needle` replaced, or `nil` when
    /// `needle` occurs zero or several times.
    static func replacingSingleOccurrence(of needle: Data, with replacement: Data, in data: Data) -> Data? {
        guard let first = data.range(of: needle),
              data.range(of: needle, in: first.upperBound..<data.endIndex) == nil else { return nil }
        var result = data
        result.replaceSubrange(first, with: replacement)
        return result
    }

    /// A fresh random base64url nonce of ``nonceByteCount`` bytes.
    public func makeNonce() -> String {
        CmxBase64URL().encode(randomBytes(count: Self.nonceByteCount))
    }

    /// `count` cryptographically random bytes.
    public func randomBytes(count: Int) -> Data {
        // SymmetricKey draws from the system CSPRNG on every platform CryptoKit supports.
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    // MARK: - Messages

    private func authenticationCode(key: SymmetricKey, message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    private static func enrollRequestMessage(
        offer: CmxPairingEnrollmentOffer,
        clientPublicKey: Data
    ) -> Data {
        message([enrollRequestLabel, offer.codeID, CmxBase64URL().encode(clientPublicKey)])
    }

    private static func enrollResponseMessage(
        offer: CmxPairingEnrollmentOffer,
        pairingID: String,
        macPublicKey: Data,
        clientPublicKey: Data
    ) -> Data {
        message([
            enrollResponseLabel,
            offer.codeID,
            pairingID,
            CmxBase64URL().encode(macPublicKey),
            CmxBase64URL().encode(clientPublicKey),
        ])
    }

    /// Joins fields with `\n`. Every field is validated to exclude `\n`
    /// (base64url, UUIDs, decimal digits, RPC method names), so the encoding
    /// is unambiguous.
    private static func message(_ parts: [String]) -> Data {
        Data(parts.joined(separator: "\n").utf8)
    }
}
