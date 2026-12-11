public import CryptoKit
public import Foundation

/// Client half of enrollment: builds the `mobile.pairing.enroll` request for
/// a scanned offer and turns the Mac's response into a stored pairing.
///
/// One instance covers one enrollment attempt; it holds the ephemeral X25519
/// private key between ``request`` and ``complete(with:)``.
///
/// ```swift
/// let client = CmxPairingEnrollmentClient(offer: offer, clientName: "iPhone")
/// let result = try await rpc.call(CmxDevicePairingCrypto.enrollMethod, client.request.wireObject)
/// let pairing = try client.complete(with: CmxPairingEnrollResponse(wireObject: result))
/// ```
public struct CmxPairingEnrollmentClient: Sendable {
    /// The enroll RPC params to send.
    public let request: CmxPairingEnrollRequest

    private let offer: CmxPairingEnrollmentOffer
    private let privateKey: Curve25519.KeyAgreement.PrivateKey

    /// Creates a client with a fresh ephemeral key pair.
    /// - Parameters:
    ///   - offer: The enrollment offer decoded from the Mac's QR.
    ///   - clientName: Device name shown in the Mac's paired-device list.
    ///   - privateKey: The ephemeral key; defaults to a fresh one. Tests inject
    ///     a fixed key.
    public init(
        offer: CmxPairingEnrollmentOffer,
        clientName: String,
        privateKey: Curve25519.KeyAgreement.PrivateKey = .init()
    ) {
        let publicKey = privateKey.publicKey.rawRepresentation
        self.offer = offer
        self.privateKey = privateKey
        self.request = CmxPairingEnrollRequest(
            codeID: offer.codeID,
            clientPublicKey: publicKey,
            clientName: clientName,
            proof: CmxDevicePairingCrypto().enrollmentRequestProof(offer: offer, clientPublicKey: publicKey)
        )
    }

    /// Verifies the Mac's response and derives the pairing.
    /// - Parameter response: The decoded enroll result.
    /// - Returns: The pairing credential to persist (in the Keychain on iOS).
    /// - Throws: ``CmxDevicePairingError/enrollmentResponseProofMismatch``
    ///   when the responder does not hold the QR's key, or a CryptoKit error
    ///   for an invalid Mac public key.
    public func complete(with response: CmxPairingEnrollResponse) throws -> CmxDevicePairingCredential {
        let crypto = CmxDevicePairingCrypto()
        guard crypto.isValidEnrollmentResponseProof(
            response.proof,
            offer: offer,
            pairingID: response.pairingID,
            macPublicKey: response.macPublicKey,
            clientPublicKey: request.clientPublicKey
        ) else {
            throw CmxDevicePairingError.enrollmentResponseProofMismatch
        }
        let macPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: response.macPublicKey)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: macPublicKey)
        return CmxDevicePairingCredential(
            pairingID: response.pairingID,
            macDeviceID: response.macDeviceID,
            secret: crypto.pairingSecret(sharedSecret: shared, offer: offer, pairingID: response.pairingID)
        )
    }
}
