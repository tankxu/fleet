import Foundation

/// The editable view of a twin's `config.json`.
///
/// Built from the raw file (``init(raw:)``), edited by the UI, then applied
/// back with ``apply(to:baseline:)``, which writes only the fields that differ
/// from `baseline` (the draft as first loaded). Fields the editor does not
/// know, and defaults the file omits, are left untouched.
public struct TwinConfigDraft: Sendable, Equatable {
    /// Commands whose allow lists the editor shows, in display order.
    public static let commandNames = ["review", "research", "vault", "status", "cancel", "supplement"]

    public var runtimeDir: String
    public var people: [TwinPersonDraft]
    public var owner: String
    public var groups: [String]
    public var commands: [String: TwinCommandRule]
    public var githubEnabled: Bool
    public var githubRepos: [String]
    public var researchRef: String
    public var researchRepos: [TwinResearchRepoDraft]
    public var levelupEnabled: Bool
    public var levelupFullText: Bool
    public var apiEnabled: Bool
    public var apiPort: Int
    public var apiTokenFile: String
    public var apiFullText: Bool
    public var telegramEnabled: Bool
    public var telegramMode: String
    public var telegramWebhookPort: Int
    public var telegramFullText: Bool
    public var vaultEnabled: Bool
    public var sessionsMode: String
    public var settingSources: String
    public var maxConcurrentSessions: Int
    /// Secret field → file path.
    public var secretPaths: [TwinSecretField: String]

    /// Reads the draft from a raw (unmerged) config document.
    public init(raw: JSONValue) {
        func value(_ path: String) -> JSONValue? { raw.value(at: path) ?? TwinConfigDefaults.values[path] }
        func bool(_ path: String) -> Bool { value(path)?.boolValue ?? false }
        func string(_ path: String) -> String { value(path)?.stringValue ?? "" }
        func int(_ path: String) -> Int { value(path)?.intValue ?? 0 }

        runtimeDir = string("runtimeDir")
        people = (raw["people"]?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { key, person in
            let ids = person["ids"]?.arrayValue?.compactMap(\.stringValue)
                ?? (key.hasPrefix("0x") ? ["levelup:\(key)"] : [])
            return TwinPersonDraft(key: key, name: person["name"]?.stringValue ?? key, ids: ids)
        }
        owner = string("owner")
        groups = raw["groups"]?.arrayValue?.compactMap(\.stringValue) ?? []
        var commands: [String: TwinCommandRule] = [:]
        for name in Self.commandNames { commands[name] = TwinCommandRule(json: value("commands.\(name)")) }
        self.commands = commands
        githubEnabled = bool("github.enabled")
        githubRepos = raw.value(at: "github.repos")?.arrayValue?.compactMap(\.stringValue) ?? []
        researchRef = string("research.ref")
        researchRepos = (raw.value(at: "research.repos")?.objectValue ?? [:]).sorted { $0.key < $1.key }
            .map { TwinResearchRepoDraft(name: $0.key, path: $0.value.stringValue ?? "") }
        levelupEnabled = bool("gateway.enabled")
        levelupFullText = bool("channels.levelup.fullText")
        apiEnabled = bool("api.enabled")
        apiPort = int("api.port")
        apiTokenFile = raw.value(at: "api.tokenFile")?.stringValue ?? ""
        apiFullText = bool("channels.api.fullText")
        telegramEnabled = bool("telegram.enabled")
        telegramMode = string("telegram.mode")
        telegramWebhookPort = int("telegram.webhook.port")
        telegramFullText = bool("channels.telegram.fullText")
        vaultEnabled = bool("vault.enabled")
        sessionsMode = string("sessions.mode")
        settingSources = string("sessions.settingSources")
        maxConcurrentSessions = int("rate.maxConcurrentSessions")
        var secrets: [TwinSecretField: String] = [:]
        for field in TwinSecretField.allCases {
            secrets[field] = raw.value(at: field.configPath)?.stringValue ?? ""
        }
        secretPaths = secrets
    }

    /// Returns `raw` with every field that differs between `self` and `baseline` written.
    ///
    /// - Parameters:
    ///   - raw: The file as loaded.
    ///   - baseline: The draft as loaded from `raw` (pass a fresh `TwinConfigDraft(raw:)` for a new file).
    public func apply(to raw: JSONValue, baseline: TwinConfigDraft) -> JSONValue {
        var doc = raw
        func put(_ changed: Bool, _ path: String, _ value: @autoclosure () -> JSONValue) {
            if changed { doc = doc.setting(value(), at: path) }
        }
        put(runtimeDir != baseline.runtimeDir, "runtimeDir", .string(runtimeDir))
        if people != baseline.people {
            var object: [String: JSONValue] = [:]
            for person in people where !person.key.isEmpty {
                object[person.key] = .object([
                    "name": .string(person.name),
                    "ids": .array(person.ids.filter { !$0.isEmpty }.map(JSONValue.string)),
                ])
            }
            doc = doc.setting(.object(object), at: "people")
        }
        put(owner != baseline.owner, "owner", .string(owner))
        put(groups != baseline.groups, "groups", .array(groups.filter { !$0.isEmpty }.map(JSONValue.string)))
        for name in Self.commandNames where commands[name] != baseline.commands[name] {
            doc = doc.setting((commands[name] ?? .people([])).json, at: "commands.\(name)")
        }
        put(githubEnabled != baseline.githubEnabled, "github.enabled", .bool(githubEnabled))
        put(githubRepos != baseline.githubRepos, "github.repos", .array(githubRepos.filter { !$0.isEmpty }.map(JSONValue.string)))
        put(researchRef != baseline.researchRef, "research.ref", .string(researchRef))
        if researchRepos != baseline.researchRepos {
            var object: [String: JSONValue] = [:]
            for repo in researchRepos where !repo.name.isEmpty { object[repo.name] = .string(repo.path) }
            doc = doc.setting(.object(object), at: "research.repos")
        }
        put(levelupEnabled != baseline.levelupEnabled, "gateway.enabled", .bool(levelupEnabled))
        put(levelupFullText != baseline.levelupFullText, "channels.levelup.fullText", .bool(levelupFullText))
        put(apiEnabled != baseline.apiEnabled, "api.enabled", .bool(apiEnabled))
        put(apiPort != baseline.apiPort, "api.port", .number(Double(apiPort)))
        put(apiTokenFile != baseline.apiTokenFile, "api.tokenFile", .string(apiTokenFile))
        put(apiFullText != baseline.apiFullText, "channels.api.fullText", .bool(apiFullText))
        put(telegramEnabled != baseline.telegramEnabled, "telegram.enabled", .bool(telegramEnabled))
        if telegramMode != baseline.telegramMode {
            // The gatekeeper requires mode and webhook.enabled to agree.
            doc = doc.setting(.string(telegramMode), at: "telegram.mode")
            doc = doc.setting(.bool(telegramMode == "webhook"), at: "telegram.webhook.enabled")
        }
        put(telegramWebhookPort != baseline.telegramWebhookPort, "telegram.webhook.port", .number(Double(telegramWebhookPort)))
        put(telegramFullText != baseline.telegramFullText, "channels.telegram.fullText", .bool(telegramFullText))
        put(vaultEnabled != baseline.vaultEnabled, "vault.enabled", .bool(vaultEnabled))
        put(sessionsMode != baseline.sessionsMode, "sessions.mode", .string(sessionsMode))
        put(settingSources != baseline.settingSources, "sessions.settingSources", .string(settingSources))
        put(maxConcurrentSessions != baseline.maxConcurrentSessions, "rate.maxConcurrentSessions", .number(Double(maxConcurrentSessions)))
        for field in TwinSecretField.allCases where secretPaths[field] != baseline.secretPaths[field] {
            doc = doc.setting(.string(secretPaths[field] ?? ""), at: field.configPath)
        }
        return doc
    }

    /// The person key that owns identity `api:<tokenName>`, if any.
    public func personOwning(identity: String) -> String? {
        people.first { $0.ids.contains(identity) }?.key
    }
}
