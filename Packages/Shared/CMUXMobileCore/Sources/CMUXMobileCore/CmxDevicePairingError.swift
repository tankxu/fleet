import Foundation

/// Failures of the local device-pairing protocol.
public enum CmxDevicePairingError: Error, Equatable, Sendable {
    /// A pairing QR's `c`/`k` enrollment fields are missing or malformed.
    case invalidEnrollmentOffer
    /// An enroll request or response is missing a field or has a malformed one.
    case malformedEnrollmentMessage
    /// The Mac's enroll-response proof did not verify: the responder does not
    /// hold the enrollment key from the QR.
    case enrollmentResponseProofMismatch
    /// A per-request auth object is missing a field or has a malformed one.
    case malformedRequestAuth
}
