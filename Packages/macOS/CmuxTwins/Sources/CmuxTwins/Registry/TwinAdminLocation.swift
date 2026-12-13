import Foundation

/// Where this build of Fleet keeps its twin registry and keychain items.
///
/// Only the release app (`com.tankxu.fleet`) uses the real locations:
/// `~/.config/fleet/twins.json` and keychain service `fleet.twin.<id>`.
/// Every other bundle id (tagged dev builds, nightly, staging, tests) gets its
/// own directory `~/.config/fleet-dev/<bundle id>/` and keychain prefix
/// `fleet-dev.<bundle id>.twin.<id>`, so a dev build can never read or
/// overwrite the real Fleet's registry or owner tokens.
public struct TwinAdminLocation: Sendable, Equatable {
    /// The release Fleet bundle identifier.
    public static let releaseBundleIdentifier = "com.tankxu.fleet"

    /// The directory holding `twins.json`.
    public let directory: URL
    /// The keychain service prefix; the service is `<prefix>.<twin id>`.
    public let keychainServicePrefix: String
    /// Whether this is the release location.
    public let isRelease: Bool

    /// Resolves the location for a bundle identifier.
    ///
    /// - Parameters:
    ///   - bundleIdentifier: `Bundle.main.bundleIdentifier`.
    ///   - homeDirectory: The user's home directory.
    public init(bundleIdentifier: String?, homeDirectory: URL) {
        let config = homeDirectory.appendingPathComponent(".config", isDirectory: true)
        if bundleIdentifier == Self.releaseBundleIdentifier {
            directory = config.appendingPathComponent("fleet", isDirectory: true)
            keychainServicePrefix = "fleet.twin"
            isRelease = true
        } else {
            let raw = bundleIdentifier ?? "unknown"
            let slug = String(raw.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "-" })
            directory = config.appendingPathComponent("fleet-dev", isDirectory: true).appendingPathComponent(slug, isDirectory: true)
            keychainServicePrefix = "fleet-dev.\(slug).twin"
            isRelease = false
        }
    }

    /// `<directory>/twins.json`.
    public var registryURL: URL { directory.appendingPathComponent("twins.json") }

    /// The keychain service for one twin's owner token.
    public func keychainService(twinID: String) -> String { "\(keychainServicePrefix).\(twinID)" }

    /// The keychain account for the owner token (spec: `fleet-admin`).
    public static let keychainAccount = "fleet-admin"
    /// The API token name, and so identity `api:fleet-admin`, the app uses.
    public static let ownerTokenName = "fleet-admin"
}
