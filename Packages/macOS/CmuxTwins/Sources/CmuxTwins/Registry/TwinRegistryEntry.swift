import Foundation

/// One twin in the registry (`twins.json`): where its gatekeeper runs and how to reach it.
///
/// Every path is absolute and every name is validated by ``validate()``,
/// because they end up as process arguments, launchd labels and keychain
/// service names.
public struct TwinRegistryEntry: Codable, Sendable, Equatable, Identifiable, Hashable {
    /// Stable id, also used in the keychain service `fleet.twin.<id>`. Lowercase letters, digits and `-`.
    public var id: String
    /// Display name, e.g. "LevelUp 工作分身".
    public var name: String
    /// The gatekeeper's runtime directory; `config.json` lives here.
    public var runtimeDir: String
    /// The work-twin source checkout whose scripts the app runs.
    public var codeDir: String
    /// The loopback API port.
    public var apiPort: Int
    /// The gatekeeper's launchd label.
    public var launchdLabel: String
    /// Absolute path of the node binary used for every script.
    public var nodeBin: String

    /// Creates an entry.
    public init(id: String, name: String, runtimeDir: String, codeDir: String, apiPort: Int, launchdLabel: String, nodeBin: String) {
        self.id = id
        self.name = name
        self.runtimeDir = runtimeDir
        self.codeDir = codeDir
        self.apiPort = apiPort
        self.launchdLabel = launchdLabel
        self.nodeBin = nodeBin
    }

    /// `<runtimeDir>/config.json`.
    public var configURL: URL { URL(fileURLWithPath: runtimeDir).appendingPathComponent("config.json") }

    /// The default runtime directory for a new twin: `/Users/Shared/work-twin-<id>`.
    public static func defaultRuntimeDir(for id: String) -> String { "/Users/Shared/work-twin-\(id)" }

    /// The default directory for a new twin's secret files: `~/.config/work-twin-<id>`.
    /// Never inside the runtime directory (in world-traversable `/Users/Shared`), and no
    /// special case for any id: an existing twin is imported, not re-created.
    public static func defaultSecretDir(for id: String, home: String) -> String {
        home + "/.config/work-twin-\(id)"
    }

    /// Checks every field; returns the problems (empty when valid).
    public func validate() -> [TwinValidationIssue] {
        var issues: [TwinValidationIssue] = []
        if !Self.isValidID(id) { issues.append(.badID) }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append(.emptyName) }
        for (field, path) in [("runtimeDir", runtimeDir), ("codeDir", codeDir), ("nodeBin", nodeBin)] where !Self.isSafeAbsolutePath(path) {
            issues.append(.pathNotAbsolute(field))
        }
        if Self.isInsideWorkspace(codeDir) { issues.append(.codeDirInWorkspace) }
        // launchd.mjs only accepts a binary named `node`.
        if (nodeBin as NSString).lastPathComponent != "node" { issues.append(.nodeNotNamedNode) }
        if !(1024...65535).contains(apiPort) { issues.append(.badPort) }
        if !Self.isValidLabel(launchdLabel) { issues.append(.badLabel) }
        return issues
    }

    /// The deployed, user-only copy of the work-twin code (see work-twin `docs/install.md`, section 0).
    public static let defaultCodeDir = "/Users/Shared/work-twin/code"
    /// The development workspace; the `builder` account can write everything below it.
    public static let workspaceRoot = "/Users/Shared/LocalDev"

    /// Whether `path`, as written or resolved, is inside ``workspaceRoot``.
    public static func isInsideWorkspace(_ path: String) -> Bool {
        let resolved = TwinCodeTrustCheck.realpath(path) ?? path
        return [path, resolved].contains { $0 == workspaceRoot || $0.hasPrefix(workspaceRoot + "/") }
    }

    /// Whether `id` is 1–32 of `a-z 0-9 -`, starting with a letter or digit.
    public static func isValidID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9-]{0,31}$"#, options: .regularExpression) != nil
    }

    /// Whether `label` is letters, digits, dots and dashes (the gatekeeper's launchd rule).
    public static func isValidLabel(_ label: String) -> Bool {
        label.range(of: #"^[A-Za-z0-9.-]{1,100}$"#, options: .regularExpression) != nil
    }

    /// Absolute, no `..` components, no NUL or newline.
    public static func isSafeAbsolutePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n") else { return false }
        return !path.split(separator: "/").contains("..")
    }
}

/// A problem found by ``TwinRegistryEntry/validate()``.
public enum TwinValidationIssue: Equatable, Sendable, Hashable {
    /// The id is not 1–32 of `a-z 0-9 -`.
    case badID
    /// The display name is empty.
    case emptyName
    /// The named path field is not a safe absolute path.
    case pathNotAbsolute(String)
    /// The port is outside 1024–65535.
    case badPort
    /// The launchd label is malformed.
    case badLabel
    /// `nodeBin` is not an executable named `node`.
    case nodeNotNamedNode
    /// `codeDir` is inside `/Users/Shared/LocalDev`, which the builder account can write.
    case codeDirInWorkspace
}
