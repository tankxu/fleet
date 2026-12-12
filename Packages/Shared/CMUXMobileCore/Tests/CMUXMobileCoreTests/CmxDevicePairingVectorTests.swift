import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

/// Known-answer vectors for the device-pairing protocol. The same values are
/// published in `docs/fleet-device-pairing.md`, so a third-party client
/// (ESP32, embedded Linux) can check its implementation byte for byte.
struct CmxDevicePairingVectorTests {
    static let offerKey = Data((0..<32).map(UInt8.init))
    static let codeID = "c0de"
    static let clientPrivateKey = Data(repeating: 0x11, count: 32)
    static let macPrivateKey = Data(repeating: 0x22, count: 32)
    static let pairingID = "11111111-2222-4333-8444-555555555555"
    static let timestampMillis: Int64 = 1_760_000_000_000
    static let nonce = "AAAAAAAAAAAAAAAAAAAAAA"
    /// The unsigned frame bytes: the `sig` member holds the placeholder.
    static let unsignedFrame = #"{"id":"1","method":"workspace.list","params":{},"auth":{"pairing_id":"11111111-2222-4333-8444-555555555555","ts":1760000000000,"nonce":"AAAAAAAAAAAAAAAAAAAAAA","sig":"fleet-sig:AAAAAAAAAAAAAAAAAAAAAA"}}"#

    @Test func knownAnswers() throws {
        let b64 = CmxBase64URL()
        let crypto = CmxDevicePairingCrypto()
        let offer = try CmxPairingEnrollmentOffer(codeID: Self.codeID, key: Self.offerKey)
        let client = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Self.clientPrivateKey)
        let mac = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Self.macPrivateKey)
        let clientPublic = client.publicKey.rawRepresentation
        let macPublic = mac.publicKey.rawRepresentation
        let requestProof = crypto.enrollmentRequestProof(offer: offer, clientPublicKey: clientPublic)
        let responseProof = crypto.enrollmentResponseProof(
            offer: offer, pairingID: Self.pairingID, macPublicKey: macPublic, clientPublicKey: clientPublic
        )
        let secret = crypto.pairingSecret(
            sharedSecret: try client.sharedSecretFromKeyAgreement(with: mac.publicKey),
            offer: offer,
            pairingID: Self.pairingID
        )
        let signature = crypto.frameSignature(secret: secret, unsignedFrame: Data(Self.unsignedFrame.utf8))
        #expect(b64.encode(clientPublic) == "e06Qm75__kTEZaIgA31gjuNYl9Me-XLwf3SJLLD3PxM")
        #expect(b64.encode(macPublic) == "D6poTtKIZ7l_Smot7l34zpdOdrcBjj8iocTPJnhXDyA")
        #expect(b64.encode(requestProof) == "jOILp6wUh2fmO4s0pB42YtU02AVoYV1Z6B0FQWJ0BN4")
        #expect(b64.encode(responseProof) == "HAslAaWvbTIQ62WCijHnQTJbj7Xl7SOrUILyanEsW_w")
        #expect(b64.encode(secret.withUnsafeBytes { Data($0) }) == "QqPCIlXUDLU466V7Bf1uJZtvLZeZV1YMyj4FR4MEvF8")
        #expect(b64.encode(signature) == "o28xiZamdxr7lZ2B2FIVUqSH0AQpnwJOY5k9s5UhzfI")

        // The frame as sent verifies after swapping the placeholder back.
        let signedFrame = Self.unsignedFrame.replacingOccurrences(
            of: "fleet-sig:\(Self.nonce)",
            with: b64.encode(signature)
        )
        let auth = CmxDevicePairingRequestAuth(
            pairingID: Self.pairingID,
            timestampMillis: Self.timestampMillis,
            nonce: Self.nonce,
            signature: signature
        )
        #expect(crypto.isValidRequestFrame(Data(signedFrame.utf8), auth: auth, secret: secret))
    }
}
