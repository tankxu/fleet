import Foundation
import Observation

/// The new-twin wizard (6 steps).
///
/// 1. Name and runtime directory (port and launchd label checked for conflicts).
/// 2. People, identities and owner.
/// 3. Group whitelist and command permissions.
/// 4. GitHub and research repositories.
/// 5. Channel switches and their secrets.
/// 6. Confirm: owner token → config (secrets written against it, then
///    `check-config`, then atomic install) → `install-profiles.sh` → registry;
///    then slot trust and optional launchd install/start.
///
/// Secrets typed in step 5 are kept as ``TwinSecret`` only until step 6 writes
/// them (``secret.mjs`` only accepts paths the config names, so they cannot
/// be written earlier) and are dropped on success, failure, or cancel.
@MainActor
@Observable
public final class TwinWizardModel {
    /// The steps.
    public enum Step: Int, CaseIterable, Sendable {
        case identity = 1, people, permissions, repositories, channels, confirm
    }

    /// A step-1 conflict.
    public enum Conflict: Equatable, Sendable, Hashable {
        case invalid(TwinValidationIssue)
        case idInRegistry
        case portInRegistry(String)
        case portInUse
        case labelInRegistry(String)
        case plistExists(String)
        case labelLoaded
        case runtimeDirInRegistry(String)
        case runtimeDirHasConfig
        case nodeMissing
        case codeDirMissing
        /// The code directory, a script or node can be modified by someone else.
        case codeUntrusted([TwinPathProblem])
        /// The runtime directory exists and is not an empty directory of the user's own.
        case runtimeDirUnsafe(TwinRuntimeDirectory.Problem)
        /// A secret or token file the new config would name already exists.
        case secretPathExists(String)
        /// A secret or token file is already used by a registered twin.
        case secretPathRegistered(String, String)
        /// A registered twin's config could not be read, so paths cannot be compared.
        case registeredConfigUnreadable(String)
    }

    /// Progress of the creation pipeline.
    public enum Phase: Equatable, Sendable {
        case editing
        case creating(String)
        case created
        case failed
    }

    public var step: Step = .identity
    public private(set) var phase: Phase = .editing
    public private(set) var isChecking = false
    public private(set) var conflicts: [Conflict] = []
    public var issue: TwinAdminIssue?
    /// `check-config` errors from the create attempt.
    public private(set) var checkErrors: [String] = []
    public private(set) var checkWarnings: [String] = []
    /// install-profiles.sh output (paths and warnings; no secrets).
    public private(set) var installLog = ""
    /// Slot directories needing a one-time Claude Code trust.
    public private(set) var slotDirectories: [String] = []
    /// launchd state after the optional install.
    public private(set) var launchdState: TwinLaunchdState?
    /// A differing plist awaiting confirmation.
    public private(set) var pendingPlistDiff: [String]?

    // Step 1
    public var twinID = "" { didSet { syncDerivedFields(oldID: oldValue) } }
    public var name = ""
    public var runtimeDir = ""
    public var codeDir: String
    public var nodeBin: String
    /// Picked automatically (first free port from 8787 not used by another twin); never shown for editing.
    public private(set) var apiPort = 8787
    public var launchdLabel = ""

    /// The config being built (steps 2–5).
    public var draft: TwinConfigDraft

    /// Step 5: secrets typed but not yet written.
    public private(set) var pendingSecrets: Set<TwinSecretField> = []
    @ObservationIgnored private var secretValues: [TwinSecretField: TwinSecret] = [:]

    @ObservationIgnored private let services: TwinServices
    @ObservationIgnored private let existing: [TwinRegistryEntry]
    @ObservationIgnored private let onCreated: @MainActor (TwinRegistryEntry) -> Void
    @ObservationIgnored private var created: TwinRegistryEntry?
    @ObservationIgnored private var issuedOwnerToken = false

    /// Creates a wizard.
    ///
    /// - Parameters:
    ///   - services: Outside-world access.
    ///   - existing: Twins already registered (conflict checks).
    ///   - codeDir: Default work-twin checkout.
    ///   - nodeBin: Default node.
    ///   - onCreated: Called once the twin is registered.
    public init(services: TwinServices, existing: [TwinRegistryEntry],
                codeDir: String = TwinRegistryEntry.defaultCodeDir,
                nodeBin: String = "/opt/homebrew/bin/node",
                onCreated: @escaping @MainActor (TwinRegistryEntry) -> Void) {
        self.services = services
        self.existing = existing
        self.codeDir = codeDir
        self.nodeBin = nodeBin
        self.onCreated = onCreated
        var draft = TwinConfigDraft(raw: .object([:]))
        draft.apiEnabled = true
        draft.levelupEnabled = false
        draft.githubEnabled = false
        draft.owner = "tank"
        draft.people = [TwinPersonDraft(key: "tank", name: "Tank", ids: ["api:tank"])]
        self.draft = draft
        apiPort = Self.pickPort(existing: existing, isFree: { _ in true })
    }

    /// The first port in 8787...8899 that no registered twin uses and `isFree` accepts.
    static func pickPort(existing: [TwinRegistryEntry], isFree: (Int) -> Bool, avoiding: Set<Int> = []) -> Int {
        let usedPorts = Set(existing.map(\.apiPort)).union(avoiding)
        return (8787...8899).first { !usedPorts.contains($0) && isFree($0) } ?? 8787
    }

    /// The entry step 1 describes.
    public var entry: TwinRegistryEntry {
        TwinRegistryEntry(id: twinID, name: name, runtimeDir: runtimeDir, codeDir: codeDir, apiPort: apiPort, launchdLabel: launchdLabel, nodeBin: nodeBin)
    }

    /// Default secret directory for the current id.
    public var secretDirectory: String { TwinRegistryEntry.defaultSecretDir(for: twinID, home: services.home) }

    private func syncDerivedFields(oldID: String) {
        if runtimeDir.isEmpty || runtimeDir == TwinRegistryEntry.defaultRuntimeDir(for: oldID) {
            runtimeDir = TwinRegistryEntry.defaultRuntimeDir(for: twinID)
        }
        let oldLabel = Self.defaultLabel(for: oldID)
        if launchdLabel.isEmpty || launchdLabel == oldLabel { launchdLabel = Self.defaultLabel(for: twinID) }
        let oldDir = TwinRegistryEntry.defaultSecretDir(for: oldID, home: services.home)
        let newDir = secretDirectory
        if draft.apiTokenFile.isEmpty || draft.apiTokenFile == oldDir + "/api-tokens.json" {
            draft.apiTokenFile = newDir + "/api-tokens.json"
        }
        for field in TwinSecretField.allCases {
            let current = draft.secretPaths[field] ?? ""
            if current.isEmpty || current == oldDir + "/" + field.defaultFileName {
                draft.secretPaths[field] = newDir + "/" + field.defaultFileName
            }
        }
    }

    /// `land.levelup.work-twin-<id>`, for every id (existing twins are imported, not re-created).
    public static func defaultLabel(for id: String) -> String {
        "land.levelup.work-twin-\(id)"
    }

    // MARK: Navigation

    /// Advances after validating the current step (step 1 runs the conflict checks).
    public func next() {
        issue = nil
        switch step {
        case .identity:
            Task {
                await checkConflicts()
                if conflicts.isEmpty { step = .people }
            }
        case .channels:
            Task {
                await checkConflicts()
                if conflicts.isEmpty { step = .confirm }
            }
        case .people:
            if draft.people.contains(where: { $0.key == draft.owner }) { step = .permissions } else { issue = .configRejected(["owner"]) }
        case .confirm:
            break
        default:
            if let next = Step(rawValue: step.rawValue + 1) { step = next }
        }
    }

    /// Goes back one step.
    public func back() {
        if let previous = Step(rawValue: step.rawValue - 1), phase == .editing || phase == .failed { step = previous }
    }

    /// Every secret and token file the new config names.
    public var newSecretPaths: [String] {
        var paths = TwinSecretField.allCases.compactMap { draft.secretPaths[$0] }
        paths.append(draft.apiTokenFile)
        return paths.filter { !$0.isEmpty }
    }

    /// Checks id, paths, port, label, code trust, the runtime directory, and that every
    /// secret path is new: not an existing file and not used by any registered twin.
    public func checkConflicts() async {
        isChecking = true
        defer { isChecking = false }
        // The port is not user-configurable: move to a free one instead of reporting a conflict.
        if existing.contains(where: { $0.apiPort == apiPort }) || !services.portIsFree(apiPort) {
            apiPort = Self.pickPort(existing: existing, isFree: services.portIsFree)
        }
        var found: [Conflict] = entry.validate().map(Conflict.invalid)
        if existing.contains(where: { $0.id == twinID }) { found.append(.idInRegistry) }
        if let other = existing.first(where: { $0.apiPort == apiPort }) { found.append(.portInRegistry(other.name)) }
        if let other = existing.first(where: { $0.launchdLabel == launchdLabel }) { found.append(.labelInRegistry(other.name)) }
        if let other = existing.first(where: { $0.runtimeDir == runtimeDir }) { found.append(.runtimeDirInRegistry(other.name)) }
        if FileManager.default.fileExists(atPath: runtimeDir + "/config.json") { found.append(.runtimeDirHasConfig) }
        else if let problem = TwinRuntimeDirectory().problems(at: runtimeDir).first { found.append(.runtimeDirUnsafe(problem)) }
        if !FileManager.default.isExecutableFile(atPath: nodeBin) { found.append(.nodeMissing) }
        if !FileManager.default.fileExists(atPath: codeDir + "/src/main.js") { found.append(.codeDirMissing) }
        else if found.isEmpty {
            let problems = services.scripts(for: entry).codeTrustProblems()
            if !problems.isEmpty { found.append(.codeUntrusted(problems)) }
        }
        found += secretPathConflicts()
        if found.isEmpty {
            if !services.portIsFree(apiPort) { found.append(.portInUse) }
            let plist = services.home + "/Library/LaunchAgents/\(launchdLabel).plist"
            if FileManager.default.fileExists(atPath: plist) { found.append(.plistExists(plist)) }
            if let state = try? await services.scripts(for: entry).launchdStatus(), state.loaded { found.append(.labelLoaded) }
        }
        conflicts = found
    }

    private func secretPathConflicts() -> [Conflict] {
        var found: [Conflict] = []
        var registered: [String: String] = [:]
        for twin in existing {
            guard let raw = try? TwinConfigWriter.load(twin.configURL) else {
                found.append(.registeredConfigUnreadable(twin.name))
                continue
            }
            for path in TwinSecretField.allCases.map(\.configPath) + ["api.tokenFile"] {
                if let value = raw.value(at: path)?.stringValue, !value.isEmpty { registered[Self.normalized(value)] = twin.name }
            }
        }
        for path in newSecretPaths {
            var info = stat()
            if lstat(path, &info) == 0 || errno != ENOENT { found.append(.secretPathExists(path)) }
            if let owner = registered[Self.normalized(path)] { found.append(.secretPathRegistered(path, owner)) }
        }
        return found
    }

    /// Resolves the parent directory so two spellings of one file compare equal.
    static func normalized(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let resolved = TwinCodeTrustCheck.realpath(parent) ?? parent
        return resolved + "/" + (path as NSString).lastPathComponent
    }

    // MARK: Secrets (step 5)

    /// Holds a secret until creation; an empty value forgets it.
    public func stageSecret(_ field: TwinSecretField, value: TwinSecret) {
        if value.isBlank {
            secretValues[field] = nil
            pendingSecrets.remove(field)
        } else {
            secretValues[field] = value
            pendingSecrets.insert(field)
        }
    }

    /// Drops every staged secret.
    public func discardSecrets() {
        secretValues.removeAll()
        pendingSecrets.removeAll()
    }

    /// The enabled channel ids, used for `alertChannels`.
    public var enabledChannels: [String] {
        var channels: [String] = []
        if draft.levelupEnabled { channels.append("levelup") }
        if draft.apiEnabled { channels.append("api") }
        if draft.telegramEnabled { channels.append("telegram") }
        return channels
    }

    /// The config document step 6 will write.
    public func buildDocument() -> JSONValue {
        var draft = draft
        draft.runtimeDir = runtimeDir
        draft.apiPort = apiPort
        if draft.telegramEnabled, draft.telegramMode == "webhook" {
            // Not user-configurable either: a free port that is not this twin's API port.
            draft.telegramWebhookPort = Self.pickPort(existing: existing, isFree: services.portIsFree, avoiding: [apiPort])
        }
        let ownerIdentity = "api:" + TwinAdminLocation.ownerTokenName
        if draft.apiEnabled, draft.personOwning(identity: ownerIdentity) == nil,
           let index = draft.people.firstIndex(where: { $0.key == draft.owner }) {
            draft.people[index].ids.append(ownerIdentity)
        }
        let base: JSONValue = .object([
            "alertChannels": .array(enabledChannels.map(JSONValue.string)),
        ])
        let baseline = TwinConfigDraft(raw: .object([:]))
        var document = draft.apply(to: base, baseline: baseline)
        // A new twin always names its own secret files: the gatekeeper's defaults point at the
        // production twin's files, so write every secret path and the token file explicitly.
        for field in TwinSecretField.allCases {
            document = document.setting(.string(draft.secretPaths[field] ?? ""), at: field.configPath)
        }
        document = document.setting(.string(draft.apiTokenFile), at: "api.tokenFile")
        for (path, value) in [("gateway.enabled", draft.levelupEnabled), ("api.enabled", draft.apiEnabled),
                              ("telegram.enabled", draft.telegramEnabled), ("github.enabled", draft.githubEnabled),
                              ("vault.enabled", draft.vaultEnabled)] {
            document = document.setting(.bool(value), at: path)
        }
        return document
    }

    // MARK: Create (step 6)

    /// Runs the creation pipeline.
    public func create() {
        guard phase == .editing || phase == .failed else { return }
        issue = nil
        checkErrors = []
        Task { await runCreate() }
    }

    private func runCreate() async {
        let entry = entry
        let services = services
        let scripts = services.scripts(for: entry)
        do {
            phase = .creating("check")
            await checkConflicts()
            guard conflicts.isEmpty else { phase = .failed; return }

            phase = .creating("directories")
            try TwinRuntimeDirectory().prepare(entry.runtimeDir)
            var secretDirs = Set(TwinSecretField.allCases.compactMap { draft.secretPaths[$0] }.filter { !$0.isEmpty }.map { ($0 as NSString).deletingLastPathComponent })
            secretDirs.insert((draft.apiTokenFile as NSString).deletingLastPathComponent)
            for dir in secretDirs { try TwinServices.ensurePrivateDirectory(dir) }

            if draft.apiEnabled {
                phase = .creating("ownerToken")
                let issued = try await scripts.createToken(name: TwinAdminLocation.ownerTokenName, tokenFile: draft.apiTokenFile)
                issuedOwnerToken = true
                try services.tokenStore.save(issued.token, service: services.location.keychainService(twinID: entry.id))
            }

            phase = .creating("config")
            let staged = secretValues
            let paths = draft.secretPaths
            let result = try await services.configWriter(for: entry).write(buildDocument(), to: entry.configURL) { tempConfig in
                for (field, secret) in staged {
                    guard let path = paths[field], !path.isEmpty else { continue }
                    _ = try await scripts.setSecret(secret, at: path, config: tempConfig)
                }
            }
            discardSecrets()
            checkWarnings = result.warnings
            guard result.ok else {
                checkErrors = result.errors
                phase = .failed
                await rollBackOwnerToken(entry: entry, scripts: scripts)
                return
            }

            phase = .creating("profiles")
            installLog = try await scripts.installProfiles()

            phase = .creating("registry")
            var registry = try await services.registry.load()
            registry.upsert(entry)
            try await services.registry.save(registry)

            let slots = max(1, draft.maxConcurrentSessions)
            slotDirectories = ["pr-review", "research"].flatMap { profile in
                (1...slots).map { "\(entry.runtimeDir)/profiles/\(profile)/slot-\($0)" }
            }
            created = entry
            issuedOwnerToken = false
            phase = .created
            onCreated(entry)
        } catch {
            discardSecrets()
            issue = TwinAdminIssue(error)
            phase = .failed
            await rollBackOwnerToken(entry: entry, scripts: scripts)
        }
    }

    /// After a failed create, revoke the owner token it issued so no unknown valid token remains.
    private func rollBackOwnerToken(entry: TwinRegistryEntry, scripts: TwinScripts) async {
        guard issuedOwnerToken else { return }
        issuedOwnerToken = false
        _ = try? await scripts.revokeToken(name: TwinAdminLocation.ownerTokenName, tokenFile: draft.apiTokenFile)
        try? services.tokenStore.delete(service: services.location.keychainService(twinID: entry.id))
    }

    /// Opens a terminal in a slot directory so the user can run `claude` once and accept trust.
    public func openTrustTerminal(_ directory: String) {
        services.openTerminal(URL(fileURLWithPath: directory, isDirectory: true))
    }

    /// Writes the launchd plist and starts the gatekeeper.
    public func installLaunchdAndStart(replace: Bool = false) {
        guard let created else { return }
        pendingPlistDiff = nil
        Task {
            do {
                let scripts = services.scripts(for: created)
                switch try await scripts.launchdInstall(replace: replace) {
                case .existsDifferent(let diff):
                    pendingPlistDiff = diff
                case .installed:
                    launchdState = try await scripts.launchd(.start)
                }
            } catch {
                issue = TwinAdminIssue(error)
            }
        }
    }

    /// Drops a pending plist diff.
    public func cancelPlistReplace() { pendingPlistDiff = nil }
}
