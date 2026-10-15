import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

/// End-to-end coverage of Fleet's local device pairing: enrollment between a
/// client and a host, then per-request signing and verification.
struct CmxDevicePairingTests {
    private let macDeviceID = "11111111-2222-4333-8444-555555555555"

    private func makeOffer() throws -> CmxPairingEnrollmentOffer {
        try CmxPairingEnrollmentOffer(
            codeID: "code-1",
            key: CmxDevicePairingCrypto().randomBytes(count: CmxPairingEnrollmentOffer.keyByteCount)
        )
    }

    /// Runs a full enrollment through the wire forms, as the RPC would.
    private func enroll(
        offer: CmxPairingEnrollmentOffer
    ) throws -> (client: CmxDevicePairingCredential, hostSecret: SymmetricKey, pairingID: String) {
        let client = CmxPairingEnrollmentClient(offer: offer, clientName: "Test phone")
        let request = try CmxPairingEnrollRequest(wireObject: client.request.wireObject)
        let responder = CmxPairingEnrollmentResponder()
        #expect(responder.isAuthentic(request, offer: offer))
        let enrollment = try responder.enroll(request, offer: offer, macDeviceID: macDeviceID)
        let response = try CmxPairingEnrollResponse(wireObject: enrollment.response.wireObject)
        let credential = try client.complete(with: response)
        return (credential, enrollment.secret, response.pairingID)
    }

    @Test func enrollmentDerivesTheSameSecretOnBothSides() throws {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        #expect(credential.pairingID == pairingID)
        #expect(credential.macDeviceID == macDeviceID)
        #expect(credential.secretData == hostSecret.withUnsafeBytes { Data($0) })
        #expect(credential.secretData.count == 32)
    }

    @Test func requestWithoutTheQRKeyIsNotAuthentic() throws {
        let offer = try makeOffer()
        let wrongOffer = try CmxPairingEnrollmentOffer(
            codeID: offer.codeID,
            key: CmxDevicePairingCrypto().randomBytes(count: 32)
        )
        let attacker = CmxPairingEnrollmentClient(offer: wrongOffer, clientName: "Attacker")
        #expect(!CmxPairingEnrollmentResponder().isAuthentic(attacker.request, offer: offer))
    }

    @Test func clientRejectsResponseFromHostWithoutTheQRKey() throws {
        // A man in the middle who answers enroll without the QR key cannot
        // forge the response proof.
        let offer = try makeOffer()
        let client = CmxPairingEnrollmentClient(offer: offer, clientName: "Phone")
        let impostorOffer = try CmxPairingEnrollmentOffer(
            codeID: offer.codeID,
            key: CmxDevicePairingCrypto().randomBytes(count: 32)
        )
        let forged = try CmxPairingEnrollmentResponder().enroll(
            client.request,
            offer: impostorOffer,
            macDeviceID: macDeviceID
        )
        #expect(throws: CmxDevicePairingError.enrollmentResponseProofMismatch) {
            try client.complete(with: forged.response)
        }
    }

    @Test func signedRequestVerifiesOnceAndRejectsReplay() async throws {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        let verifier = CmxDevicePairingVerifier()
        await verifier.replaceSecrets([pairingID: hostSecret])
        let now = Date()

        let auth = credential.signedAuth(method: "workspace.list", now: now)
        let wired = try #require(try CmxDevicePairingRequestAuth(wireObject: auth.wireObject))
        #expect(try await verifier.verify(wired, method: "workspace.list", now: now) == pairingID)

        await #expect(throws: CmxDevicePairingVerifier.Failure.replayedNonce) {
            try await verifier.verify(wired, method: "workspace.list", now: now)
        }
    }

    @Test func signatureCoversTheMethod() async throws {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        let verifier = CmxDevicePairingVerifier()
        await verifier.replaceSecrets([pairingID: hostSecret])
        let auth = credential.signedAuth(method: "workspace.list")
        await #expect(throws: CmxDevicePairingVerifier.Failure.badSignature) {
            try await verifier.verify(auth, method: "terminal.input")
        }
    }

    @Test func staleTimestampIsRejected() async throws {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        let verifier = CmxDevicePairingVerifier()
        await verifier.replaceSecrets([pairingID: hostSecret])
        let signedAt = Date(timeIntervalSince1970: 1_000_000)
        let auth = credential.signedAuth(method: "workspace.list", now: signedAt)
        await #expect(throws: CmxDevicePairingVerifier.Failure.staleTimestamp) {
            try await verifier.verify(auth, method: "workspace.list", now: signedAt.addingTimeInterval(301))
        }
    }

    @Test func revokedPairingIsRejected() async throws {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        let verifier = CmxDevicePairingVerifier()
        await verifier.replaceSecrets([pairingID: hostSecret])
        await verifier.replaceSecrets([:])
        await #expect(throws: CmxDevicePairingVerifier.Failure.unknownPairing) {
            try await verifier.verify(credential.signedAuth(method: "workspace.list"), method: "workspace.list")
        }
    }

    @Test func authWireParsing() throws {
        // Not a pairing auth object at all: nil, so other auth kinds can be tried.
        #expect(try CmxDevicePairingRequestAuth(wireObject: ["attach_token": "x"]) == nil)
        // A pairing auth object with a bad field is an error, not a fallthrough.
        #expect(throws: CmxDevicePairingError.malformedRequestAuth) {
            try CmxDevicePairingRequestAuth(wireObject: [
                "pairing_id": "p", "ts": 1, "nonce": "bad\nnonce", "sig": "AAAA",
            ])
        }
        #expect(throws: CmxDevicePairingError.malformedRequestAuth) {
            try CmxDevicePairingRequestAuth(wireObject: [
                "pairing_id": "p", "ts": true, "nonce": "n", "sig": CmxBase64URL().encode(Data(count: 32)),
            ])
        }
    }

    @Test func base64URLRoundTrip() {
        let bytes = Data((0...255).map(UInt8.init))
        let text = CmxBase64URL().encode(bytes)
        #expect(!text.contains("+") && !text.contains("/") && !text.contains("="))
        #expect(CmxBase64URL().decode(text) == bytes)
        #expect(CmxBase64URL().decode("ab+c") == nil)
    }
}
