public import Foundation

/// Unpadded base64url (RFC 4648 §5) used by the device-pairing wire format.
///
/// Every binary value in the pairing protocol (keys, proofs, signatures,
/// nonces) travels as unpadded base64url so it is safe in a URL query and in
/// JSON without escaping, and so small clients (ESP32, embedded Linux) can
/// encode it with any stock base64 routine plus a character swap.
public struct CmxBase64URL: Sendable {
    /// Creates the stateless codec.
    public init() {}

    /// Encodes `data` as unpadded base64url.
    /// - Parameter data: The bytes to encode.
    /// - Returns: The base64url text, without `=` padding.
    public func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes unpadded (or padded) base64url text.
    /// - Parameter text: The base64url text.
    /// - Returns: The decoded bytes, or `nil` when `text` is not base64url.
    public func decode(_ text: String) -> Data? {
        guard !text.contains("+"), !text.contains("/") else { return nil }
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = base64.count % 4
        if padding > 0 {
            base64.append(String(repeating: "=", count: 4 - padding))
        }
        return Data(base64Encoded: base64)
    }
}
