public import CMUXMobileCore
public import Foundation
internal import CmuxMobileSupport

/// Secure storage for device-pairing credentials, one per paired Mac.
///
/// The app supplies a Keychain-backed implementation through
/// ``MobileSyncRuntime/devicePairingCredentials``; tests use an in-memory one.
public protocol CmxDevicePairingCredentialStoring: Sendable {
    /// The stored credential for the Mac with `macDeviceID`, or `nil`.
    func credential(forMacDeviceID macDeviceID: String) async -> CmxDevicePairingCredential?
    /// Stores `credential`, replacing any earlier one for the same Mac.
    /// - Throws: When secure storage rejects the write.
    func save(_ credential: CmxDevicePairingCredential) async throws
    /// Deletes the credential for the Mac with `macDeviceID`, if any.
    func removeCredential(forMacDeviceID macDeviceID: String) async
}

/// A store that holds nothing; the default for runtimes that never pair.
public struct CmxNoDevicePairingCredentials: CmxDevicePairingCredentialStoring {
    /// Creates the empty store.
    public init() {}

    public func credential(forMacDeviceID macDeviceID: String) async -> CmxDevicePairingCredential? { nil }

    public func save(_ credential: CmxDevicePairingCredential) async throws {
        throw MobileShellConnectionError.authorizationFailed(
            L10n.string(
                "mobile.pairing.credentialStoreUnavailable",
                defaultValue: "This build cannot store pairing credentials."
            )
        )
    }

    public func removeCredential(forMacDeviceID macDeviceID: String) async {}
}
