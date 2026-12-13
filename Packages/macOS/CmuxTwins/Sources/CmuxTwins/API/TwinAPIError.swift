import Foundation

/// Why an API call failed.
public enum TwinAPIError: Error, Equatable, Sendable {
    /// The address is not `http://127.0.0.1:<port>`.
    case notLoopback
    /// The port is out of range.
    case badPort
    /// No owner token in the keychain.
    case noToken
    /// The process on the port did not prove it is this twin's gatekeeper; no token was sent.
    case instanceNotVerified
    /// Nothing answered on the port.
    case unreachable
    /// HTTP error with the gatekeeper's error code (`unauthorized`, `owner_only`, …).
    case http(Int, String)
    /// The response exceeded the size cap.
    case tooLarge
    /// The response was not the expected JSON.
    case badResponse
}
