import Foundation

/// Where the app keeps each twin's owner API token (identity `api:fleet-admin`).
public protocol TwinOwnerTokenStoring: Sendable {
    /// The token for `service`, or `nil` when none is stored.
    func token(service: String) throws -> TwinSecret?
    /// Stores (or replaces) the token for `service`.
    func save(_ token: TwinSecret, service: String) throws
    /// Deletes the token for `service`; no error when absent.
    func delete(service: String) throws
}
