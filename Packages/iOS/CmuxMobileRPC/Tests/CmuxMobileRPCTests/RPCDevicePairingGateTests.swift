import CMUXMobileCore
import CryptoKit
import Foundation
import Testing
@testable import CmuxMobileRPC

/// The client half of Fleet device pairing: which credential a client signs
/// with, and that a scanned QR enrolls exactly once.
@Suite struct RPCDevicePairingGateTests {
    private let route = try! CmxAttachRoute(
        id: "tailscale",
        kind: .tailscale,
        endpoint: .hostPort(host: "100.64.0.5", port: 58465),
        priority: 10
    )

    private func ticket(macDeviceID: String = "", offer: CmxPairingEnrollmentOffer? = nil) throws -> CmxAttachTicket {
        try CmxAttachTicket(
            workspaceID: "",
            terminalID: nil,
            macDeviceID: macDeviceID,
            macDisplayName: nil,
            routes: [route],
            pairingEnrollment: offer
        )
    }

    private func offer() throws -> CmxPairingEnrollmentOffer {
        try CmxPairingEnrollmentOffer(codeID: "code", key: CmxDevicePairingCrypto().randomBytes(count: 32))
    }

    /// A fake Mac: answers enroll exactly like the host would and counts calls.
    private actor FakeMac {
        let offer: CmxPairingEnrollmentOffer
        private(set) var enrollCount = 0

        init(offer: CmxPairingEnrollmentOffer) { self.offer = offer }

        func enroll(_ request: CmxPairingEnrollRequest) throws -> CmxPairingEnrollResponse {
            enrollCount += 1
            guard enrollCount == 1 else {
                throw MobileShellConnectionError.rpcError("pairing_code_invalid", "used")
            }
            return try CmxPairingEnrollmentResponder()
                .enroll(request, offer: offer, macDeviceID: "mac-1")
                .response
        }
    }

    @Test func storedCredentialIsUsedWithoutEnrolling() async throws {
        let store = TestDevicePairingCredentials(pairsEveryMac: false)
        let stored = CmxDevicePairingCredential(
            pairingID: "p1", macDeviceID: "mac-1", secret: SymmetricKey(size: .bits256)
        )
        try await store.save(stored)
        let gate = RPCDevicePairingGate(
            ticket: try ticket(macDeviceID: "mac-1"),
            store: store,
            clientName: "Phone",
            enrollments: CmxDevicePairingEnrollments()
        )
        let credential = try await gate.credential { _ in
            Issue.record("must not enroll when a credential is stored")
            return [:]
        }
        #expect(credential?.pairingID == "p1")
    }

    @Test func unpairedTicketWithoutOfferHasNoCredential() async throws {
        let gate = RPCDevicePairingGate(
            ticket: try ticket(macDeviceID: "mac-1"),
            store: TestDevicePairingCredentials(pairsEveryMac: false),
            clientName: "Phone",
            enrollments: CmxDevicePairingEnrollments()
        )
        #expect(try await gate.credential { _ in [:] } == nil)
    }

    @Test func clientsBuiltFromOneQRShareOneEnrollment() async throws {
        let offer = try offer()
        let mac = FakeMac(offer: offer)
        let store = TestDevicePairingCredentials(pairsEveryMac: false)
        let ledger = CmxDevicePairingEnrollments()
        let scanned = try ticket(offer: offer)
        let gates = (0..<3).map { _ in
            RPCDevicePairingGate(ticket: scanned, store: store, clientName: "Phone", enrollments: ledger)
        }
        var pairingIDs: Set<String> = []
        for gate in gates {
            let credential = try await gate.credential { request in try await mac.enroll(request).wireObject }
            pairingIDs.insert(try #require(credential).pairingID)
        }
        #expect(pairingIDs.count == 1)
        #expect(await mac.enrollCount == 1)
        let saved = await store.savedCredentials()
        #expect(saved.map(\.macDeviceID) == ["mac-1"])
    }

    @Test func usedOfferSurfacesAsAuthorizationFailure() async throws {
        let gate = RPCDevicePairingGate(
            ticket: try ticket(offer: try offer()),
            store: TestDevicePairingCredentials(pairsEveryMac: false),
            clientName: "Phone",
            enrollments: CmxDevicePairingEnrollments()
        )
        do {
            _ = try await gate.credential { _ in
                throw MobileShellConnectionError.rpcError("pairing_code_invalid", "used")
            }
            Issue.record("a used offer must not enroll")
        } catch MobileShellConnectionError.authorizationFailed(let message) {
            #expect(message == "used")
        }
    }

    private struct UnreachableMac: Error {}

    /// A dial failure during enroll is a network problem, not a refused
    /// pairing; reporting it as an authorization failure hid "can't reach the
    /// Mac" behind "the Mac didn't accept the pairing".
    @Test func transportFailureDuringEnrollIsNotAnAuthorizationFailure() async throws {
        let gate = RPCDevicePairingGate(
            ticket: try ticket(offer: try offer()),
            store: TestDevicePairingCredentials(pairsEveryMac: false),
            clientName: "Phone",
            enrollments: CmxDevicePairingEnrollments()
        )
        await #expect(throws: UnreachableMac.self) {
            try await gate.credential { _ in throw UnreachableMac() }
        }
    }

    @Test func responseFromHostWithoutTheQRKeyIsRejected() async throws {
        let offer = try offer()
        let impostor = FakeMac(offer: try CmxPairingEnrollmentOffer(
            codeID: offer.codeID,
            key: CmxDevicePairingCrypto().randomBytes(count: 32)
        ))
        let store = TestDevicePairingCredentials(pairsEveryMac: false)
        let gate = RPCDevicePairingGate(
            ticket: try ticket(offer: offer),
            store: store,
            clientName: "Phone",
            enrollments: CmxDevicePairingEnrollments()
        )
        await #expect(throws: MobileShellConnectionError.self) {
            try await gate.credential { request in try await impostor.enroll(request).wireObject }
        }
        #expect(await store.savedCredentials().isEmpty)
    }
}
