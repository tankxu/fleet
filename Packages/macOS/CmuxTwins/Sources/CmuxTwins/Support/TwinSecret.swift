import Foundation

/// A secret value (token, PAT, key) that prints as `<redacted>`.
///
/// String interpolation, `print`, `dump`, `String(describing:)` and
/// `Mirror` all go through the redacting conformances below, so a secret
/// that ends up in a log line, an error message or a crash breadcrumb by
/// mistake shows no content. Read the value only with ``reveal()``, at the
/// one place that needs it (stdin of `secret.mjs`, the one-time token sheet,
/// the keychain).
///
/// Swift strings cannot be reliably zeroed; holders keep a ``TwinSecret``
/// only as long as needed and drop it right after use.
public struct TwinSecret: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    /// Wraps a secret value.
    public init(_ value: String) {
        self.value = value
    }

    /// The secret itself.
    public func reveal() -> String { value }

    /// Whether the value is empty after trimming whitespace.
    public var isBlank: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// UTF-8 bytes for a child's stdin.
    public func utf8Data() -> Data { Data(value.utf8) }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
