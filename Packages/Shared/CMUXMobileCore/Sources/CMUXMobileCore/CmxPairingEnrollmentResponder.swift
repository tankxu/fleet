public import CryptoKit
public import Foundation

/// Host half of enrollment: checks a `mobile.pairing.enroll` request against
/// the offer it names and produces the response plus the secret to store.
///
/// Pure and stateless; the Mac owns offer lookup, single-use consumption, and
/// persistence around it.
public struct CmxPairingEnrollmentResponder: Sendable {
    /// What a successful enrollment yields on the host.
    public struct Enrollment: Sendable {
        /// The RPC result to send back.
        public let response: CmxPairingEnrollResponse
        /// The pairing secret to store under ``CmxPairingEnrollResponse/pairingID``.
        public let secret: SymmetricKey
    }

    /// Creates the stateless responder.
    public init() {}

    /// Whether `request` proves knowledge of `offer`'s key. Check this before
    /// consuming the offer so a forged request cannot burn a valid QR.
    public func isAuthentic(_ request: CmxPairingEnrollRequest, offer: CmxPairingEnrollmentOffer) -> Bool {
        request.codeID == offer.codeID
            && CmxDevicePairingCrypto().isValidEnrollmentRequestProof(
                request.proof,
                offer: offer,
                clientPublicKey: request.clientPublicKey
            )
    }

    /// Completes enrollment for an authentic request.
    /// - Parameters:
    ///   - request: The enroll request; must already pass ``isAuthentic(_:offer:)``.
    ///   - offer: The offer the request names.
    ///   - macDeviceID: The Mac's stable device id, echoed to the client.
    ///   - pairingID: The id to assign; defaults to a fresh lowercase UUID.
    ///   - privateKey: The Mac's ephemeral key; defaults to a fresh one.
    /// - Returns: The response and the derived secret.
    /// - Throws: A CryptoKit error for an invalid client public key.
    public func enroll(
        _ request: CmxPairingEnrollRequest,
        offer: CmxPairingEnrollmentOffer,
        macDeviceID: String,
        pairingID: String = UUID().uuidString.lowercased(),
        privateKey: Curve25519.KeyAgreement.PrivateKey = .init()
    ) throws -> Enrollment {
        let crypto = CmxDevicePairingCrypto()
        let clientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: request.clientPublicKey)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: clientKey)
        let macPublicKey = privateKey.publicKey.rawRepresentation
        let response = CmxPairingEnrollResponse(
            pairingID: pairingID,
            macPublicKey: macPublicKey,
            macDeviceID: macDeviceID,
            proof: crypto.enrollmentResponseProof(
                offer: offer,
                pairingID: pairingID,
                macPublicKey: macPublicKey,
                clientPublicKey: request.clientPublicKey
            )
        )
        return Enrollment(
            response: response,
            secret: crypto.pairingSecret(sharedSecret: shared, offer: offer, pairingID: pairingID)
        )
    }
}
