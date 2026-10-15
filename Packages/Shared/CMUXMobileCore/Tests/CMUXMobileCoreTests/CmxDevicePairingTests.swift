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

    private func request(_ method: String, params: [String: Any] = [:]) -> [String: Any] {
        ["id": UUID().uuidString, "method": method, "params": params]
    }

    /// Parses the auth member back out of a signed frame, as the host does.
    private func auth(of frame: Data) throws -> CmxDevicePairingRequestAuth {
        let object = try #require(try JSONSerialization.jsonObject(with: frame) as? [String: Any])
        let auth = try #require(object["auth"] as? [String: Any])
        return try #require(try CmxDevicePairingRequestAuth(wireObject: auth))
    }

    private func pairedVerifier() async throws -> (CmxDevicePairingCredential, CmxDevicePairingVerifier) {
        let (credential, hostSecret, pairingID) = try enroll(offer: makeOffer())
        let verifier = CmxDevicePairingVerifier()
        await verifier.replaceSecrets([pairingID: hostSecret])
        return (credential, verifier)
    }

    @Test func signedFrameVerifiesOnceAndRejectsReplay() async throws {
        let (credential, verifier) = try await pairedVerifier()
        let now = Date()
        let frame = try credential.signedRequestFrame(request("workspace.list"), now: now)
        #expect(try await verifier.verify(try auth(of: frame), frame: frame, now: now) == credential.pairingID)
        await #expect(throws: CmxDevicePairingVerifier.Failure.replayedNonce) {
            try await verifier.verify(try auth(of: frame), frame: frame, now: now)
        }
    }

    @Test func signatureCoversMethodAndParams() async throws {
        // A man in the middle who captures a signed frame cannot re-aim it at
        // another method or change its params.
        let (credential, verifier) = try await pairedVerifier()
        let frame = try credential.signedRequestFrame(
            request("terminal.input", params: ["text": "ls\n"])
        )
        let text = try #require(String(data: frame, encoding: .utf8))
        for tampered in [
            text.replacingOccurrences(of: "terminal.input", with: "terminal.inpux"),
            text.replacingOccurrences(of: #""ls\n""#, with: #""rm\n""#),
        ] {
            #expect(tampered != text)
            let tamperedFrame = Data(tampered.utf8)
            await #expect(throws: CmxDevicePairingVerifier.Failure.badSignature) {
                try await verifier.verify(try auth(of: tamperedFrame), frame: tamperedFrame)
            }
        }
    }

    @Test func otherAuthMembersAreKept() throws {
        let (credential, _, _) = try enroll(offer: makeOffer())
        var base = request("workspace.list")
        base["auth"] = ["attach_token": "ticket"]
        let frame = try credential.signedRequestFrame(base)
        let object = try #require(try JSONSerialization.jsonObject(with: frame) as? [String: Any])
        #expect((object["auth"] as? [String: Any])?["attach_token"] as? String == "ticket")
    }

    @Test func staleTimestampIsRejected() async throws {
        let (credential, verifier) = try await pairedVerifier()
        let signedAt = Date(timeIntervalSince1970: 1_000_000)
        let frame = try credential.signedRequestFrame(request("workspace.list"), now: signedAt)
        await #expect(throws: CmxDevicePairingVerifier.Failure.staleTimestamp) {
            try await verifier.verify(try auth(of: frame), frame: frame, now: signedAt.addingTimeInterval(301))
        }
    }

    @Test func revokedPairingIsRejected() async throws {
        let (credential, verifier) = try await pairedVerifier()
        await verifier.replaceSecrets([:])
        let frame = try credential.signedRequestFrame(request("workspace.list"))
        await #expect(throws: CmxDevicePairingVerifier.Failure.unknownPairing) {
            try await verifier.verify(try auth(of: frame), frame: frame)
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
