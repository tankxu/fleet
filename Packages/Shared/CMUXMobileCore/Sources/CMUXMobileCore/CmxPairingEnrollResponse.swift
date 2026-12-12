public import Foundation

/// Result of a successful `mobile.pairing.enroll` RPC.
///
/// ```json
/// {"pairing_id": "…", "mac_public_key": "…", "mac_device_id": "…", "proof": "…"}
/// ```
///
/// `mac_public_key` is a raw 32-byte X25519 key and `proof` is
/// ``CmxDevicePairingCrypto/enrollmentResponseProof(offer:pairingID:macPublicKey:clientPublicKey:)``,
/// both base64url. A client must verify `proof` before trusting the pairing.
public struct CmxPairingEnrollResponse: Equatable, Sendable {
    /// The Mac-assigned pairing id (a lowercase UUID).
    public let pairingID: String
    /// The Mac's raw 32-byte X25519 public key for this enrollment.
    public let macPublicKey: Data
    /// The Mac's stable device id.
    public let macDeviceID: String
    /// HMAC proof that the Mac holds the offer's key.
    public let proof: Data

    /// Creates a response from its parts.
    public init(pairingID: String, macPublicKey: Data, macDeviceID: String, proof: Data) {
        self.pairingID = pairingID
        self.macPublicKey = macPublicKey
        self.macDeviceID = macDeviceID
        self.proof = proof
    }

    /// Parses an RPC result.
    /// - Parameter wireObject: The decoded JSON result dictionary.
    /// - Throws: ``CmxDevicePairingError/malformedEnrollmentMessage`` when any
    ///   field is missing or malformed.
    public init(wireObject: [String: Any]) throws {
        guard let pairingID = wireObject["pairing_id"] as? String,
              CmxDevicePairingRequestAuth.isValidToken(pairingID, maxLength: 64),
              let keyText = wireObject["mac_public_key"] as? String,
              let macPublicKey = CmxBase64URL().decode(keyText),
              macPublicKey.count == 32,
              let macDeviceID = wireObject["mac_device_id"] as? String,
              !macDeviceID.isEmpty,
              let proofText = wireObject["proof"] as? String,
              let proof = CmxBase64URL().decode(proofText),
              proof.count == 32 else {
            throw CmxDevicePairingError.malformedEnrollmentMessage
        }
        self.init(pairingID: pairingID, macPublicKey: macPublicKey, macDeviceID: macDeviceID, proof: proof)
    }

    /// The JSON-serializable result.
    public var wireObject: [String: Any] {
        [
            "pairing_id": pairingID,
            "mac_public_key": CmxBase64URL().encode(macPublicKey),
            "mac_device_id": macDeviceID,
            "proof": CmxBase64URL().encode(proof),
        ]
    }
}
