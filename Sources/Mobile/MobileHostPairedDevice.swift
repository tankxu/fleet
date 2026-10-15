import Foundation

/// One device paired with this Mac through the local pairing protocol.
///
/// Persisted in the paired-device file (see ``MobileHostDevicePairingService``).
/// `secret` is the base64url pairing secret the device signs requests with;
/// the Mac needs the secret itself, not a hash, to verify HMAC signatures, so
/// the file is written owner-only (0600).
struct MobileHostPairedDevice: Codable, Equatable, Sendable, Identifiable {
    let pairingID: String
    var name: String
    let secret: String
    let createdAt: Date

    var id: String { pairingID }
}
