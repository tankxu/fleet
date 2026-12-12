public import Foundation

/// The one-time enrollment credential a Mac shows in its pairing QR.
///
/// A device that scans the QR proves it saw the code by HMAC-ing its
/// enrollment request with ``key``; the key itself never crosses the network,
/// so a passive observer on the LAN learns nothing usable and an active one
/// cannot complete enrollment. ``codeID`` is a public handle the Mac uses to
/// find the matching key. Each offer enrolls exactly one device and expires
/// on the Mac after a short TTL.
///
/// In the QR the offer rides as `c=<codeID>&k=<base64url key>`.
public struct CmxPairingEnrollmentOffer: Equatable, Sendable {
    /// The exact length of ``key`` in bytes.
    public static let keyByteCount = 32

    /// Public lookup handle for the offer; base64url, 1–64 characters.
    public let codeID: String
    /// The secret enrollment key (exactly ``keyByteCount`` bytes).
    public let key: Data

    /// Creates an offer after validating both fields.
    /// - Parameters:
    ///   - codeID: Public lookup handle; base64url characters only, 1–64 long.
    ///   - key: The secret enrollment key; exactly ``keyByteCount`` bytes.
    /// - Throws: ``CmxDevicePairingError/invalidEnrollmentOffer`` when either
    ///   field is malformed.
    public init(codeID: String, key: Data) throws {
        guard Self.isValidCodeID(codeID), key.count == Self.keyByteCount else {
            throw CmxDevicePairingError.invalidEnrollmentOffer
        }
        self.codeID = codeID
        self.key = key
    }

    /// Whether `value` is a well-formed code id (base64url, 1–64 characters).
    public static func isValidCodeID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte)
                || (65...90).contains(byte)
                || (97...122).contains(byte)
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
        }
    }
}
