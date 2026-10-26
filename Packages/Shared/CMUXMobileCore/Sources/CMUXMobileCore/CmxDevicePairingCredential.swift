public import CryptoKit
public import Foundation

/// A completed device pairing: what a client keeps to sign requests to one Mac.
///
/// The Mac keeps the same ``pairingID`` and ``secret`` in its paired-device
/// store. Persist ``secretData`` only in secure storage (the Keychain on iOS).
public struct CmxDevicePairingCredential: Sendable {
    /// The Mac-assigned pairing id.
    public let pairingID: String
    /// The paired Mac's device id, canonicalized like
    /// ``CmxAttachTicket/macDeviceID`` so credential lookups by a ticket's id
    /// match whatever case the Mac reported.
    public let macDeviceID: String
    /// The 32-byte pairing secret.
    public let secret: SymmetricKey

    /// Creates a credential from its parts.
    public init(pairingID: String, macDeviceID: String, secret: SymmetricKey) {
        self.pairingID = pairingID
        self.macDeviceID = cmxCanonicalDeviceID(macDeviceID)
        self.secret = secret
    }

    /// The raw secret bytes, for persistence.
    public var secretData: Data {
        secret.withUnsafeBytes { Data($0) }
    }

    /// Serializes and signs one request.
    /// - Parameters:
    ///   - request: The request object; an existing `auth` member is kept and
    ///     extended.
    ///   - now: The signing time.
    /// - Returns: The frame payload to send (JSON bytes, without the length prefix).
    public func signedRequestFrame(_ request: [String: Any], now: Date = Date()) throws -> Data {
        let crypto = CmxDevicePairingCrypto()
        return try crypto.signedRequestFrame(
            request,
            secret: secret,
            pairingID: pairingID,
            now: now,
            nonce: crypto.makeNonce()
        )
    }
}
