import CMUXMobileCore
internal import CmuxMobileSupport
import Foundation

/// Resolves the device-pairing credential one ``MobileCoreRPCClient`` signs
/// with, enrolling first when the client was built from a fresh v4 pairing QR.
///
/// Lookup order: the credential already resolved by this client; the stored
/// credential for the ticket's Mac; enrollment with the ticket's one-time
/// offer. Enrollment goes through the runtime's shared
/// ``CmxDevicePairingEnrollments`` ledger, because the Mac accepts each offer
/// exactly once and several clients may be built from one scanned ticket.
actor RPCDevicePairingGate {
    /// Sends the unauthenticated enroll request and returns the RPC result.
    typealias Enroll = @Sendable (CmxPairingEnrollRequest) async throws -> [String: Any]

    private let ticket: CmxAttachTicket
    private let store: any CmxDevicePairingCredentialStoring
    private let clientName: String
    private let enrollments: CmxDevicePairingEnrollments
    private var resolved: CmxDevicePairingCredential?

    init(
        ticket: CmxAttachTicket,
        store: any CmxDevicePairingCredentialStoring,
        clientName: String,
        enrollments: CmxDevicePairingEnrollments
    ) {
        self.ticket = ticket
        self.store = store
        self.clientName = clientName
        self.enrollments = enrollments
    }

    /// The credential to sign with, or `nil` when this client has none and
    /// cannot enroll (the Mac was never paired from this device).
    /// - Parameter enroll: Sends `mobile.pairing.enroll`; called at most once.
    /// - Throws: An enrollment failure, mapped for the pairing UI.
    func credential(enroll: @escaping Enroll) async throws -> CmxDevicePairingCredential? {
        if let resolved { return resolved }
        if let stored = await store.credential(forMacDeviceID: ticket.macDeviceID) {
            resolved = stored
            return stored
        }
        guard let offer = ticket.pairingEnrollment else { return nil }
        do {
            let credential = try await enrollments.credential(for: offer) { [store, clientName] in
                let client = CmxPairingEnrollmentClient(offer: offer, clientName: clientName)
                let result = try await enroll(client.request)
                let credential = try client.complete(with: CmxPairingEnrollResponse(wireObject: result))
                try await store.save(credential)
                return credential
            }
            resolved = credential
            return credential
        } catch {
            throw Self.pairingError(for: error)
        }
    }

    /// Forgets the credential after the Mac reports the pairing revoked, so
    /// the next attempt fails fast and the UI asks for a new QR.
    func handleRevocation() async {
        let macDeviceID = resolved?.macDeviceID ?? ticket.macDeviceID
        resolved = nil
        guard !macDeviceID.isEmpty else { return }
        await store.removeCredential(forMacDeviceID: macDeviceID)
    }

    private static func pairingError(for error: any Error) -> any Error {
        switch error {
        case let connection as MobileShellConnectionError:
            if case .rpcError(.some("pairing_code_invalid"), let message) = connection {
                return MobileShellConnectionError.authorizationFailed(message)
            }
            return connection
        // Only a failure of the pairing itself (a malformed or forged
        // exchange, or a Keychain write) is an authorization failure. A dial
        // or timeout passes through, so the UI says the Mac is unreachable
        // instead of claiming it refused the pairing.
        case is CmxDevicePairingError:
            return enrollmentFailed
        case let nsError as NSError where nsError.domain == NSOSStatusErrorDomain:
            return enrollmentFailed
        default:
            return error
        }
    }

    private static var enrollmentFailed: MobileShellConnectionError {
        .authorizationFailed(
            L10n.string(
                "mobile.pairing.enrollmentFailed",
                defaultValue: "Pairing failed. Show a new QR code on the Mac and scan it again."
            )
        )
    }
}
