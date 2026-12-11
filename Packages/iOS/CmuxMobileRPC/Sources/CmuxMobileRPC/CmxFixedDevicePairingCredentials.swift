public import CMUXMobileCore
public import CryptoKit
public import Foundation

/// A credential store that answers every Mac with one fixed credential.
///
/// For tests and previews only: it makes any scripted host look like an
/// already-paired Mac, so tests about transport, queuing, or UI need not run
/// an enrollment. Never use it in a production runtime.
public struct CmxFixedDevicePairingCredentials: CmxDevicePairingCredentialStoring {
    /// The pairing id the fixed credential carries.
    public static let pairingID = "test-pairing"

    private let secret: SymmetricKey

    /// Creates the store with an all-sevens secret.
    public init(secret: SymmetricKey = SymmetricKey(data: Data(repeating: 7, count: 32))) {
        self.secret = secret
    }

    public func credential(forMacDeviceID macDeviceID: String) async -> CmxDevicePairingCredential? {
        CmxDevicePairingCredential(pairingID: Self.pairingID, macDeviceID: macDeviceID, secret: secret)
    }

    public func save(_ credential: CmxDevicePairingCredential) async throws {}

    public func removeCredential(forMacDeviceID macDeviceID: String) async {}
}
