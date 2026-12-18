import Darwin
import Foundation
import Observation

/// One twin's detail page: overview, config, tasks, audit, slots, secrets & channels.
///
/// Reads come from the loopback API (or `cli.js status` while the gatekeeper
/// is stopped); every write goes through ``TwinScripts`` or
/// ``TwinConfigWriter``. Secret values are accepted only as ``TwinSecret``,
/// handed to `secret.mjs` on stdin and dropped; the only plaintext the model
/// ever keeps is ``issuedToken``, shown once and cleared by ``dismissIssuedToken()``.
@MainActor
@Observable
public final class TwinDetailModel {
    /// The six tabs.
    public enum Tab: String, CaseIterable, Sendable {
        case overview, config, tasks, audit, slots, secrets
    }

    /// The gatekeeper's state as the overview shows it.
    public enum GatekeeperState: Equatable, Sendable {
        /// Not known yet.
        case unknown
        /// `/v1/health` answers.
        case running
        /// Nothing answers.
        case stopped
        /// The config fails `check-config` (the gatekeeper would refuse to start).
        case configError
    }

    /// An outcome to show after an action.
    public enum Notice: Equatable, Sendable {
        /// Saved; the gatekeeper must restart to pick it up.
        case savedRestartNeeded
        /// Secret written.
        case secretSaved(TwinSecretField)
        /// Secret revoked and its channel turned off.
        case secretRevoked(TwinSecretField)
        /// Token revoked.
        case tokenRevoked(String)
        /// Owner token stored in the keychain.
        case ownerTokenStored
        /// Slot isolation outcome.
        case unisolate(String, TwinUnisolateOutcome)
        /// launchd action done.
        case launchd(TwinLaunchdState)
    }

    /// The twin.
    public let entry: TwinRegistryEntry
    /// Selected tab. API-backed tabs load on first selection: the gatekeeper allows
    /// 30 requests per minute per token, so the page does not fetch what is not shown.
    public var tab: Tab = .overview {
        didSet { if !loadedTabs.contains(tab) { refreshCurrentTab() } }
    }
    @ObservationIgnored private var loadedTabs: Set<Tab> = []
    /// A long-running action is in flight.
    public private(set) var isBusy = false
    /// Last problem.
    public var issue: TwinAdminIssue?
    /// Last success notice.
    public var notice: Notice?

    // Overview
    public private(set) var state: GatekeeperState = .unknown
    public private(set) var health: TwinHealth?
    public private(set) var launchdState: TwinLaunchdState?
    public private(set) var configCheck: TwinCheckResult?
    public private(set) var alerts: [String] = []
    /// When launchd has the job loaded but it is not running: the ALERT tail from
    /// `cli.js status`, usually saying why the gatekeeper refused to start.
    public private(set) var startupAlerts: [String] = []
    /// A plist exists with different contents; these diff lines await confirmation.
    public private(set) var pendingPlistDiff: [String]?
    /// Why the code directory, its scripts or node are not trusted (empty = trusted).
    /// While non-empty, no script runs.
    public private(set) var codeProblems: [TwinPathProblem] = []
    /// Problems the gatekeeper's own integrity check reported (exit 3 `code_dir_unsafe`,
    /// or `config_dir_unsafe` / `node_unsafe` from launchd install).
    public private(set) var integrityProblems: TwinScriptFailure?
    /// A change (config, revoked secret, admin token) takes effect only after the
    /// gatekeeper restarts; the page offers a restart until it happens.
    public private(set) var restartPending = false

    // Config
    /// The draft being edited.
    public var draft: TwinConfigDraft?
    /// Errors from the last rejected save, shown in place.
    public private(set) var configErrors: [String] = []
    /// Warnings from the last check.
    public private(set) var configWarnings: [String] = []
    @ObservationIgnored private var rawConfig: JSONValue?
    @ObservationIgnored private var baseline: TwinConfigDraft?

    // Tasks
    public private(set) var tasks: [TwinTaskSummary] = []

    // Audit
    public private(set) var auditRows: [TwinAuditRow] = []
    /// Kind filter (`nil` = all).
    public var auditKind: String? {
        didSet { applyAuditFilter() }
    }
    /// Kinds seen so far, for the filter menu.
    public private(set) var auditKinds: [String] = []
    public private(set) var auditHasNext = false
    public var auditHasPrevious: Bool { !auditStack.isEmpty }
    @ObservationIgnored private var auditAll: [TwinAuditRow] = []
    @ObservationIgnored private var auditSince = 0
    @ObservationIgnored private var auditNext = 0
    @ObservationIgnored private var auditStack: [Int] = []
    /// Rows per audit page.
    public static let auditPageSize = 50

    // Slots
    public private(set) var slots: [TwinSlotStatus] = []

    // Secrets & channels
    public private(set) var tokens: [TwinAPITokenInfo] = []
    public private(set) var secretStatus: [TwinSecretField: TwinSecretFileStatus] = [:]
    public private(set) var ownerTokenInKeychain = false
    /// A freshly issued token, shown once.
    public private(set) var issuedToken: TwinIssuedToken?

    @ObservationIgnored private let services: TwinServices
    @ObservationIgnored private let scripts: TwinScripts
    @ObservationIgnored private let client: TwinAPIClient?
    @ObservationIgnored private let writer: TwinConfigWriter

    /// Creates the model.
    public convenience init(entry: TwinRegistryEntry, services: TwinServices) {
        self.init(entry: entry, services: services, scripts: services.scripts(for: entry))
    }

    /// Creates the model with a given script runner (tests inject one with a trust double).
    init(entry: TwinRegistryEntry, services: TwinServices, scripts: TwinScripts) {
        self.entry = entry
        self.services = services
        self.scripts = scripts
        client = try? services.client(for: entry)
        writer = TwinConfigWriter(checker: { path in try await scripts.checkConfig(at: path) })
    }

    /// The config file path.
    public var configPath: String { entry.configURL.path }

    /// The keychain service for this twin's owner token.
    public var keychainService: String { services.location.keychainService(twinID: entry.id) }

    /// Derived transcript path for a task.
    public func transcriptPath(for task: TwinTaskSummary) -> String? {
        task.transcriptPath(runtimeDir: entry.runtimeDir, home: services.home)
    }

    // MARK: Loading

    /// Loads the local state (config, secret metadata) and the overview.
    public func refreshAll() {
        loadedTabs = [tab]
        Task {
            await loadConfig()
            await refreshSecrets()
            await refreshOverview()
            if tab != .overview { await load(tab) }
        }
    }

    /// Reloads the selected tab.
    public func refreshCurrentTab() {
        loadedTabs.insert(tab)
        let tab = tab
        Task { await load(tab) }
    }

    private func load(_ tab: Tab) async {
        switch tab {
        case .overview: await refreshOverview()
        case .config: await loadConfig()
        case .tasks, .slots:
            loadedTabs.formUnion([.tasks, .slots])
            await refreshSlotsAndTasks()
        case .audit: await loadAudit(since: auditSince, resetStack: false)
        case .secrets: await refreshSecrets()
        }
    }

    func refreshOverview() async {
        codeProblems = scripts.codeTrustProblems()
        do {
            launchdState = try await scripts.launchdStatus()
            integrityProblems = nil
        } catch let failure as TwinScriptFailure where failure.isIntegrityRefusal {
            integrityProblems = failure
        } catch {
            launchdState = nil
        }
        do {
            configCheck = try await scripts.checkConfig(at: configPath)
        } catch let failure as TwinScriptFailure where failure.isIntegrityRefusal {
            integrityProblems = failure
            configCheck = nil
        } catch {
            configCheck = nil
            issue = TwinAdminIssue(error)
        }
        if let launchd = launchdState, launchd.loaded, !launchd.running {
            startupAlerts = (try? await scripts.offlineStatus())?.alertLines ?? []
        } else {
            startupAlerts = []
        }
        guard let client else { state = .stopped; return }
        if await client.isResponding() {
            state = .running
            do {
                health = try await client.health()
                alerts = try await client.alerts(limit: 20)
            } catch {
                if let failure = error as? TwinScriptFailure, failure.isIntegrityRefusal { integrityProblems = failure }
                issue = TwinAdminIssue(error)
            }
        } else {
            health = nil
            alerts = []
            state = configCheck?.ok == false ? .configError : .stopped
        }
    }

    func refreshSlotsAndTasks() async {
        var offline: TwinOfflineStatus?
        // cli.js status reads the database read-only; it also carries each task's slot and session id.
        do { offline = try await scripts.offlineStatus() } catch { noteFailure(error) }
        if let client, await client.isResponding() {
            do {
                slots = try await client.slots()
                let byID = Dictionary((offline?.recentTasks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                tasks = try await client.tasks().map { $0.merging(byID[$0.id]) }.sorted { $0.id > $1.id }
                return
            } catch {
                noteFailure(error)
            }
        }
        if let offline {
            slots = offline.slots
            tasks = offline.recentTasks.sorted { $0.id > $1.id }
        }
    }

    func loadConfig() async {
        do {
            var info = stat()
            if lstat(configPath, &info) == 0, info.st_uid != getuid() {
                issue = .configNotOwned(configPath)
            }
            let raw = try TwinConfigWriter.load(entry.configURL)
            rawConfig = raw
            let loaded = TwinConfigDraft(raw: raw)
            baseline = loaded
            draft = loaded
            configErrors = []
        } catch {
            issue = TwinAdminIssue(error)
        }
    }

    func refreshSecrets() async {
        let draft = draft ?? baseline
        var status: [TwinSecretField: TwinSecretFileStatus] = [:]
        for field in TwinSecretField.allCases {
            // lstat only; never opens the file.
            status[field] = .probe(path: draft?.secretPaths[field] ?? "")
        }
        secretStatus = status
        ownerTokenInKeychain = ((try? services.tokenStore.token(service: keychainService)) ?? nil) != nil
        if let file = draft?.apiTokenFile, !file.isEmpty {
            do { tokens = try await scripts.listTokens(tokenFile: file) } catch { noteFailure(error) }
        } else {
            tokens = []
        }
    }

    // MARK: Audit paging

    /// Loads the next audit page.
    public func auditNextPage() {
        guard auditHasNext else { return }
        let next = auditNext
        auditStack.append(auditSince)
        Task { await loadAudit(since: next, resetStack: false) }
    }

    /// Loads the previous audit page.
    public func auditPreviousPage() {
        guard let previous = auditStack.popLast() else { return }
        Task { await loadAudit(since: previous, resetStack: false) }
    }

    func loadAudit(since: Int, resetStack: Bool) async {
        if resetStack { auditStack = [] }
        guard let client, await client.isResponding() else {
            auditAll = []
            applyAuditFilter()
            return
        }
        do {
            let page = try await client.audit(sinceID: since, limit: Self.auditPageSize)
            auditSince = since
            auditNext = page.nextSinceID
            auditHasNext = page.rows.count == Self.auditPageSize
            auditAll = page.rows
            auditKinds = Array(Set(auditKinds + page.rows.map(\.kind))).sorted()
            applyAuditFilter()
        } catch {
            noteFailure(error)
        }
    }

    private func applyAuditFilter() {
        auditRows = auditKind.map { kind in auditAll.filter { $0.kind == kind } } ?? auditAll
    }

    // MARK: Gatekeeper control

    /// Starts the gatekeeper (installs the plist first when missing).
    public func start() { run { model in
        if model.launchdState?.plistExists != true {
            switch try await model.scripts.launchdInstall(replace: false) {
            case .installed: break
            case .existsDifferent(let diff):
                model.pendingPlistDiff = diff
                return
            }
        }
        let state = try await model.scripts.launchd(.start)
        model.notice = .launchd(state)
        if state.loaded { model.restartPending = false }
        await model.client?.resetVerification()
    } }

    /// Stops the gatekeeper.
    public func stop() { run { model in
        model.notice = .launchd(try await model.scripts.launchd(.stop))
        await model.client?.resetVerification()
    } }

    /// `launchd.mjs restart`: `kickstart -k` when loaded (really restarts a running job),
    /// `bootstrap` when not.
    public func restart() { run { model in
        let state = try await model.scripts.launchd(.restart)
        model.notice = .launchd(state)
        if state.loaded { model.restartPending = false }
        await model.client?.resetVerification()
    } }

    /// Replaces a differing plist after the user confirmed ``pendingPlistDiff``.
    public func confirmPlistReplace() {
        pendingPlistDiff = nil
        run { model in
            _ = try await model.scripts.launchdInstall(replace: true)
            model.notice = .launchd(try await model.scripts.launchd(.start))
        }
    }

    /// Drops a pending plist diff without replacing.
    public func cancelPlistReplace() { pendingPlistDiff = nil }

    // MARK: Config

    /// Validates the draft with `check-config` and writes it atomically; errors stay in ``configErrors``.
    public func saveConfig() {
        guard let draft, let raw = rawConfig, let baseline else { return }
        let document = draft.apply(to: raw, baseline: baseline)
        run { model in
            let result = try await model.writer.write(document, to: model.entry.configURL)
            model.configWarnings = result.warnings
            if result.ok {
                model.configErrors = []
                model.notice = .savedRestartNeeded
                model.restartPending = true
                await model.loadConfig()
            } else {
                model.configErrors = result.errors
            }
        }
    }

    /// Discards draft edits.
    public func revertConfig() {
        draft = baseline
        configErrors = []
    }

    /// Whether the draft differs from the file.
    public var configIsDirty: Bool { draft != nil && draft != baseline }

    // MARK: Slots

    /// Lifts a slot's isolation (the script refuses if a claude process may remain).
    public func unisolate(_ slot: TwinSlotStatus) {
        guard let number = slot.number else { return }
        run { model in
            let outcome = try await model.scripts.unisolate(profile: slot.profile, slot: number)
            model.notice = .unisolate(slot.id, outcome)
            await model.refreshSlotsAndTasks()
        }
    }

    // MARK: Tokens

    /// Issues a token; the plaintext lands in ``issuedToken`` for one display.
    public func issueToken(name: String) {
        guard let file = draft?.apiTokenFile, !file.isEmpty else { return }
        run { model in
            model.issuedToken = try await model.scripts.createToken(name: name, tokenFile: file)
            await model.refreshSecrets()
        }
    }

    /// Forgets the one-time token (sheet closed).
    public func dismissIssuedToken() {
        issuedToken = nil
    }

    /// Revokes a token; revoking `fleet-admin` also deletes the keychain copy.
    public func revokeToken(_ name: String) {
        guard let file = draft?.apiTokenFile, !file.isEmpty else { return }
        run { model in
            try await model.scripts.revokeToken(name: name, tokenFile: file)
            if name == TwinAdminLocation.ownerTokenName {
                try model.services.tokenStore.delete(service: model.keychainService)
            }
            model.notice = .tokenRevoked(name)
            await model.refreshSecrets()
        }
    }

    /// Issues the `fleet-admin` token straight into the keychain (never displayed) and
    /// adds identity `api:fleet-admin` to the owner's ids if missing.
    public func setUpOwnerToken() {
        guard let draft, let raw = rawConfig, let baseline, !draft.apiTokenFile.isEmpty else { return }
        run { model in
            let identity = "api:" + TwinAdminLocation.ownerTokenName
            if draft.personOwning(identity: identity) == nil {
                var updated = baseline
                guard let index = updated.people.firstIndex(where: { $0.key == updated.owner }) else {
                    throw TwinAdminIssue.configRejected(["owner"])
                }
                updated.people[index].ids.append(identity)
                let result = try await model.writer.write(updated.apply(to: raw, baseline: baseline), to: model.entry.configURL)
                guard result.ok else { throw TwinAdminIssue.configRejected(result.errors) }
                await model.loadConfig()
            }
            let issued = try await model.scripts.createToken(name: TwinAdminLocation.ownerTokenName, tokenFile: draft.apiTokenFile)
            do {
                try model.services.tokenStore.save(issued.token, service: model.keychainService)
            } catch {
                // Nobody holds the plaintext now: revoke it rather than leave an unknown valid token.
                _ = try? await model.scripts.revokeToken(name: TwinAdminLocation.ownerTokenName, tokenFile: draft.apiTokenFile)
                throw error
            }
            model.notice = .ownerTokenStored
            model.restartPending = true
            await model.client?.resetVerification()
            await model.refreshSecrets()
        }
    }

    // MARK: Channel secrets

    /// Writes a channel secret via `secret.mjs` (stdin). The path is the one the saved config names.
    public func setSecret(_ field: TwinSecretField, value: TwinSecret) {
        guard let path = baseline?.secretPaths[field], !path.isEmpty else { return }
        run { model in
            try TwinServices.ensurePrivateDirectory((path as NSString).deletingLastPathComponent)
            model.secretStatus[field] = try await model.scripts.setSecret(value, at: path, config: model.configPath)
            model.notice = .secretSaved(field)
        }
    }

    /// Deletes a channel secret and turns its channel off in the config.
    public func revokeSecret(_ field: TwinSecretField) {
        guard let path = baseline?.secretPaths[field], !path.isEmpty, let raw = rawConfig else { return }
        run { model in
            // Delete first: revoking must remove the secret even if the config change is rejected.
            model.secretStatus[field] = try await model.scripts.clearSecret(at: path, config: model.configPath)
            var document = raw
            for (key, value) in field.revocationChanges { document = document.setting(value, at: key) }
            let result = try await model.writer.write(document, to: model.entry.configURL)
            if !result.ok { model.configErrors = result.errors }
            model.notice = .secretRevoked(field)
            model.restartPending = true
            await model.loadConfig()
        }
    }

    /// Clears anything secret this page holds (navigating away).
    public func discardSecrets() {
        issuedToken = nil
    }

    // MARK: Plumbing

    /// Records a failure; an integrity refusal (exit 3) is also kept for the overview.
    private func noteFailure(_ error: any Error) {
        if let failure = error as? TwinScriptFailure, failure.isIntegrityRefusal { integrityProblems = failure }
        issue = TwinAdminIssue(error)
    }

    private func run(_ action: @escaping @MainActor (TwinDetailModel) async throws -> Void) {
        isBusy = true
        issue = nil
        notice = nil
        Task {
            do {
                try await action(self)
            } catch {
                noteFailure(error)
            }
            isBusy = false
            await refreshOverview()
        }
    }
}
