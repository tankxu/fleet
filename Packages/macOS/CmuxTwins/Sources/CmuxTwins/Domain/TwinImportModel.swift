import Darwin
import Foundation
import Observation

/// Registers an existing twin without touching it.
///
/// Only the registry entry is written (runtimeDir, codeDir, port, label,
/// node). No config is written, no secret is set, no token is issued or
/// rotated. After importing, the user creates the Fleet admin token on the
/// twin's "Secrets & Channels" tab when they choose to.
@MainActor
@Observable
public final class TwinImportModel {
    /// A reason the import is refused.
    public enum Problem: Equatable, Sendable, Hashable {
        case invalid(TwinValidationIssue)
        case idInRegistry
        case portInRegistry(String)
        case labelInRegistry(String)
        case runtimeDirInRegistry(String)
        /// `<runtimeDir>/config.json` is missing.
        case noConfig
        /// `config.json` is not a regular file of the user's own.
        case configNotOwned
        /// The code directory, a script or node can be modified by someone else.
        case codeUntrusted([TwinPathProblem])
        case codeDirMissing
        case nodeMissing
    }

    public var twinID = ""
    public var name = ""
    public var runtimeDir = "/Users/Shared/work-twin"
    public var codeDir = TwinRegistryEntry.defaultCodeDir
    public var nodeBin = "/opt/homebrew/bin/node"
    /// Read from the twin's own config.json by ``check()``; never typed by the user.
    public private(set) var apiPort = 8787
    public var launchdLabel = "land.levelup.work-twin"
    public private(set) var problems: [Problem] = []
    public private(set) var isImported = false
    public var issue: TwinAdminIssue?

    @ObservationIgnored private let services: TwinServices
    @ObservationIgnored private let existing: [TwinRegistryEntry]
    @ObservationIgnored private let onImported: @MainActor (TwinRegistryEntry) -> Void

    /// Creates the model.
    public init(services: TwinServices, existing: [TwinRegistryEntry], onImported: @escaping @MainActor (TwinRegistryEntry) -> Void) {
        self.services = services
        self.existing = existing
        self.onImported = onImported
    }

    /// The entry to register.
    public var entry: TwinRegistryEntry {
        TwinRegistryEntry(id: twinID, name: name, runtimeDir: runtimeDir, codeDir: codeDir, apiPort: apiPort, launchdLabel: launchdLabel, nodeBin: nodeBin)
    }

    /// Fills port from the twin's own config (read-only; secrets are never read).
    public func readPortFromConfig() {
        guard let raw = try? TwinConfigWriter.load(entry.configURL), let port = raw.value(at: "api.port")?.intValue else { return }
        apiPort = port
    }

    /// Validates without writing anything.
    public func check() {
        readPortFromConfig()
        var found: [Problem] = entry.validate().map(Problem.invalid)
        if existing.contains(where: { $0.id == twinID }) { found.append(.idInRegistry) }
        if let other = existing.first(where: { $0.apiPort == apiPort }) { found.append(.portInRegistry(other.name)) }
        if let other = existing.first(where: { $0.launchdLabel == launchdLabel }) { found.append(.labelInRegistry(other.name)) }
        if let other = existing.first(where: { $0.runtimeDir == runtimeDir }) { found.append(.runtimeDirInRegistry(other.name)) }
        var info = stat()
        if lstat(entry.configURL.path, &info) != 0 { found.append(.noConfig) }
        else if (info.st_mode & S_IFMT) != S_IFREG || info.st_uid != getuid() { found.append(.configNotOwned) }
        if !FileManager.default.isExecutableFile(atPath: nodeBin) { found.append(.nodeMissing) }
        if !FileManager.default.fileExists(atPath: codeDir + "/src/main.js") { found.append(.codeDirMissing) }
        else if !found.contains(where: { if case .invalid = $0 { return true } else { return false } }) {
            let trust = services.scripts(for: entry).codeTrustProblems()
            if !trust.isEmpty { found.append(.codeUntrusted(trust)) }
        }
        problems = found
    }

    /// Registers the twin if ``check()`` passes. Writes only the registry.
    public func importTwin() {
        check()
        guard problems.isEmpty else { return }
        let entry = entry
        Task {
            do {
                var registry = try await services.registry.load()
                registry.upsert(entry)
                try await services.registry.save(registry)
                isImported = true
                onImported(entry)
            } catch {
                issue = TwinAdminIssue(error)
            }
        }
    }
}
