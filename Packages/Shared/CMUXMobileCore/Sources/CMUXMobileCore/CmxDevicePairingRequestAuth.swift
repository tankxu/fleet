public import Foundation

/// The signed auth object a paired device attaches to every RPC request.
///
/// On the wire it is the request envelope's `auth` member:
///
/// ```json
/// {"pairing_id": "…", "ts": 1760000000000, "nonce": "…", "sig": "…"}
/// ```
///
/// `sig` is ``CmxDevicePairingCrypto/frameSignature(secret:unsignedFrame:)``
/// over the whole request frame, in base64url. The pairing secret itself is
/// never sent.
public struct CmxDevicePairingRequestAuth: Equatable, Sendable {
    /// Wire key for ``pairingID``.
    public static let pairingIDKey = "pairing_id"
    /// Wire key for ``timestampMillis``.
    public static let timestampKey = "ts"
    /// Wire key for ``nonce``.
    public static let nonceKey = "nonce"
    /// Wire key for ``signature``.
    public static let signatureKey = "sig"

    /// The Mac-assigned pairing id.
    public let pairingID: String
    /// Signing time in milliseconds since the Unix epoch.
    public let timestampMillis: Int64
    /// Fresh base64url nonce; the Mac rejects a nonce it has already seen.
    public let nonce: String
    /// The raw HMAC-SHA256 signature bytes.
    public let signature: Data

    /// Creates an auth object from already-computed parts.
    public init(pairingID: String, timestampMillis: Int64, nonce: String, signature: Data) {
        self.pairingID = pairingID
        self.timestampMillis = timestampMillis
        self.nonce = nonce
        self.signature = signature
    }

    /// Parses the wire `auth` object, or returns `nil` when it is not a
    /// device-pairing auth object (no `pairing_id`).
    /// - Parameter wireObject: The decoded JSON `auth` dictionary.
    /// - Throws: ``CmxDevicePairingError/malformedRequestAuth`` when
    ///   `pairing_id` is present but another field is missing or malformed.
    public init?(wireObject: [String: Any]) throws {
        guard let pairingID = wireObject[Self.pairingIDKey] as? String else { return nil }
        guard Self.isValidToken(pairingID, maxLength: 64),
              let timestampMillis = Self.int64(wireObject[Self.timestampKey]),
              let nonce = wireObject[Self.nonceKey] as? String,
              Self.isValidToken(nonce, maxLength: 64),
              let signatureText = wireObject[Self.signatureKey] as? String,
              let signature = CmxBase64URL().decode(signatureText),
              signature.count == 32 else {
            throw CmxDevicePairingError.malformedRequestAuth
        }
        self.init(pairingID: pairingID, timestampMillis: timestampMillis, nonce: nonce, signature: signature)
    }

    /// The JSON-serializable wire form.
    public var wireObject: [String: Any] {
        [
            Self.pairingIDKey: pairingID,
            Self.timestampKey: timestampMillis,
            Self.nonceKey: nonce,
            Self.signatureKey: CmxBase64URL().encode(signature),
        ]
    }

    private static func int64(_ value: Any?) -> Int64? {
        switch value {
        case let number as NSNumber:
            // Reject booleans and fractional values that JSONSerialization
            // also surfaces as NSNumber.
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let doubleValue = number.doubleValue
            guard doubleValue == doubleValue.rounded(.towardZero) else { return nil }
            return number.int64Value
        case let int as Int:
            return Int64(int)
        default:
            return nil
        }
    }

    /// Whether `value` is non-empty base64url/UUID text (`A–Z a–z 0–9 - _`) of
    /// at most `maxLength` characters; this is what keeps the signed message
    /// encoding unambiguous.
    static func isValidToken(_ value: String, maxLength: Int) -> Bool {
        (1...maxLength).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte)
                || (65...90).contains(byte)
                || (97...122).contains(byte)
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
        }
    }
}
