public import CMUXMobileCore
public import Foundation

/// Process-wide ledger of enrollments, keyed by QR offer, so every RPC client
/// built from one scanned pairing code shares a single enrollment.
///
/// The Mac accepts each offer exactly once, while the shell may build several
/// clients (control, focused terminal, lanes) from the same scanned ticket
/// before any of them has learned the Mac's device id. The runtime holds one
/// instance for the app's lifetime.
public actor CmxDevicePairingEnrollments {
    private var tasks: [String: Task<CmxDevicePairingCredential, any Error>] = [:]

    /// Creates an empty ledger.
    public init() {}

    /// The credential for `offer`, running `enroll` only for the first caller.
    /// A failed enrollment is forgotten so a retry can run it again.
    /// - Parameters:
    ///   - offer: The scanned offer.
    ///   - enroll: Performs the enrollment and persists the credential.
    /// - Returns: The enrolled credential.
    public func credential(
        for offer: CmxPairingEnrollmentOffer,
        enroll: @escaping @Sendable () async throws -> CmxDevicePairingCredential
    ) async throws -> CmxDevicePairingCredential {
        if let task = tasks[offer.codeID] {
            return try await task.value
        }
        let task = Task { try await enroll() }
        tasks[offer.codeID] = task
        do {
            return try await task.value
        } catch {
            tasks.removeValue(forKey: offer.codeID)
            throw error
        }
    }
}
