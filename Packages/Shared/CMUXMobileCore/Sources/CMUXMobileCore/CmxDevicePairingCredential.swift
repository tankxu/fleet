public import CryptoKit
public import Foundation

/// A completed device pairing: what a client keeps to sign requests to one Mac.
///
/// The Mac keeps the same ``pairingID`` and ``secret`` in its paired-device
/// store. Persist ``secretData`` only in secure storage (the Keychain on iOS).
public struct CmxDevicePairingCredential: Sendable {
    /// The Mac-assigned pairing id.
    public let pairingID: String
    /// The paired Mac's device id.
    public let macDeviceID: String
    /// The 32-byte pairing secret.
    public let secret: SymmetricKey

    /// Creates a credential from its parts.
    public init(pairingID: String, macDeviceID: String, secret: SymmetricKey) {
        self.pairingID = pairingID
        self.macDeviceID = macDeviceID
        self.secret = secret
    }

    /// The raw secret bytes, for persistence.
    public var secretData: Data {
        secret.withUnsafeBytes { Data($0) }
    }

    /// Signs one request for `method`.
    /// - Parameters:
    ///   - method: The RPC method being called.
    ///   - now: The signing time.
    /// - Returns: The auth object to attach to the request envelope.
    public func signedAuth(method: String, now: Date = Date()) -> CmxDevicePairingRequestAuth {
        let crypto = CmxDevicePairingCrypto()
        return crypto.signedRequestAuth(
            secret: secret,
            pairingID: pairingID,
            method: method,
            now: now,
            nonce: crypto.makeNonce()
        )
    }
}
