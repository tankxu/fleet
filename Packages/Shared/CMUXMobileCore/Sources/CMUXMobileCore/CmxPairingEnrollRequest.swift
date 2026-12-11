public import Foundation

/// Params of the unauthenticated `mobile.pairing.enroll` RPC.
///
/// ```json
/// {"code_id": "…", "client_public_key": "…", "client_name": "Tank's iPhone", "proof": "…"}
/// ```
///
/// `client_public_key` is a raw 32-byte X25519 key and `proof` is
/// ``CmxDevicePairingCrypto/enrollmentRequestProof(offer:clientPublicKey:)``,
/// both base64url.
public struct CmxPairingEnrollRequest: Equatable, Sendable {
    /// Longest accepted ``clientName``, in characters.
    public static let maximumClientNameLength = 80

    /// The enrollment offer's public code id.
    public let codeID: String
    /// The client's raw 32-byte X25519 public key.
    public let clientPublicKey: Data
    /// Human-readable device name shown in the Mac's paired-device list.
    public let clientName: String
    /// HMAC proof that the client holds the offer's key.
    public let proof: Data

    /// Creates a request from its parts.
    public init(codeID: String, clientPublicKey: Data, clientName: String, proof: Data) {
        self.codeID = codeID
        self.clientPublicKey = clientPublicKey
        self.clientName = clientName
        self.proof = proof
    }

    /// Parses RPC params.
    /// - Parameter wireObject: The decoded JSON params dictionary.
    /// - Throws: ``CmxDevicePairingError/malformedEnrollmentMessage`` when any
    ///   field is missing or malformed.
    public init(wireObject: [String: Any]) throws {
        guard let codeID = wireObject["code_id"] as? String,
              CmxPairingEnrollmentOffer.isValidCodeID(codeID),
              let keyText = wireObject["client_public_key"] as? String,
              let clientPublicKey = CmxBase64URL().decode(keyText),
              clientPublicKey.count == 32,
              let proofText = wireObject["proof"] as? String,
              let proof = CmxBase64URL().decode(proofText),
              proof.count == 32 else {
            throw CmxDevicePairingError.malformedEnrollmentMessage
        }
        let rawName = (wireObject["client_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = String(rawName.prefix(Self.maximumClientNameLength))
        self.init(
            codeID: codeID,
            clientPublicKey: clientPublicKey,
            clientName: name.isEmpty ? "Unnamed device" : name,
            proof: proof
        )
    }

    /// The JSON-serializable params.
    public var wireObject: [String: Any] {
        [
            "code_id": codeID,
            "client_public_key": CmxBase64URL().encode(clientPublicKey),
            "client_name": clientName,
            "proof": CmxBase64URL().encode(proof),
        ]
    }
}
