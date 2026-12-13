import Foundation

/// `GET /v1/health` with the owner token.
public struct TwinHealth: Sendable, Equatable {
    /// Channel id → ready.
    public var channels: [String: Bool]
    /// Active task count.
    public var activeTasks: Int
    /// Gatekeeper pid.
    public var pid: Int?
    /// When the gatekeeper started.
    public var startedAt: Date?
    /// Git commit of the gatekeeper code.
    public var version: String?
    /// The ancestor-directory memory check.
    public var ancestors: TwinAncestorCheck?
    /// Per-profile slot summary.
    public var slotSummary: [TwinProfileSlotSummary]

    /// Creates a health snapshot.
    public init(channels: [String: Bool] = [:], activeTasks: Int = 0, pid: Int? = nil, startedAt: Date? = nil, version: String? = nil, ancestors: TwinAncestorCheck? = nil, slotSummary: [TwinProfileSlotSummary] = []) {
        self.channels = channels
        self.activeTasks = activeTasks
        self.pid = pid
        self.startedAt = startedAt
        self.version = version
        self.ancestors = ancestors
        self.slotSummary = slotSummary
    }

    init(json: JSONValue) {
        var channels: [String: Bool] = [:]
        for (key, value) in json["channels"]?.objectValue ?? [:] { channels[key] = value.boolValue ?? false }
        let summary = (json["slots"]?.objectValue ?? [:]).map { profile, value in
            TwinProfileSlotSummary(
                profile: profile,
                total: value["total"]?.intValue ?? 0,
                busy: value["busy"]?.intValue ?? 0,
                isolated: value["isolated"]?.arrayValue?.count ?? 0
            )
        }.sorted { $0.profile < $1.profile }
        self.init(
            channels: channels,
            activeTasks: json["active_tasks"]?.intValue ?? 0,
            pid: json["pid"]?.intValue,
            startedAt: json["started_at"]?.dateValue,
            version: json["version"]?.stringValue,
            ancestors: json["ancestors"].map(TwinAncestorCheck.init(json:)),
            slotSummary: summary
        )
    }
}

/// The gatekeeper's ancestor-directory check summary.
public struct TwinAncestorCheck: Sendable, Equatable {
    /// No problems.
    public var ok: Bool
    /// Up to 20 problem lines.
    public var problems: [String]
    /// Total problems.
    public var count: Int

    /// Creates a summary.
    public init(ok: Bool, problems: [String], count: Int) {
        self.ok = ok
        self.problems = problems
        self.count = count
    }

    init(json: JSONValue) {
        let problems = json["problems"]?.arrayValue?.compactMap(\.stringValue) ?? []
        self.init(ok: json["ok"]?.boolValue ?? problems.isEmpty, problems: problems, count: json["count"]?.intValue ?? problems.count)
    }
}

/// Slots of one profile, summarized.
public struct TwinProfileSlotSummary: Sendable, Equatable, Hashable {
    /// `pr-review` or `research`.
    public var profile: String
    /// Slot count.
    public var total: Int
    /// Busy slots.
    public var busy: Int
    /// Isolated slots.
    public var isolated: Int
}

/// One slot (`admin/slots`, `cli.js status`).
public struct TwinSlotStatus: Sendable, Equatable, Identifiable, Hashable {
    /// `pr-review` or `research`.
    public var profile: String
    /// `slot-K`.
    public var slot: String
    /// Whether a task (or the gatekeeper's prepare/cleanup) holds it.
    public var busy: Bool
    /// The task running in it.
    public var taskID: Int?
    /// That task's type.
    public var taskType: String?
    /// That task's status.
    public var taskStatus: String?
    /// The claude session id.
    public var sessionID: String?
    /// Whether the slot is isolated.
    public var isolated: Bool
    /// Why.
    public var isolatedReason: String?
    /// Whether Claude Code trusts the slot path (`nil` = unknown).
    public var trusted: Bool?
    /// Ancestor-directory problems (includes "槽位不存在" when not installed).
    public var ancestorProblems: [String]

    public var id: String { "\(profile)/\(slot)" }

    /// The slot number K from `slot-K`.
    public var number: Int? { Int(slot.replacingOccurrences(of: "slot-", with: "")) }

    /// Creates a slot.
    public init(profile: String, slot: String, busy: Bool = false, taskID: Int? = nil, taskType: String? = nil, taskStatus: String? = nil, sessionID: String? = nil, isolated: Bool = false, isolatedReason: String? = nil, trusted: Bool? = nil, ancestorProblems: [String] = []) {
        self.profile = profile
        self.slot = slot
        self.busy = busy
        self.taskID = taskID
        self.taskType = taskType
        self.taskStatus = taskStatus
        self.sessionID = sessionID
        self.isolated = isolated
        self.isolatedReason = isolatedReason
        self.trusted = trusted
        self.ancestorProblems = ancestorProblems
    }

    init?(json: JSONValue) {
        guard let profile = json["profile"]?.stringValue, let slot = json["slot"]?.stringValue else { return nil }
        self.init(
            profile: profile, slot: slot,
            busy: json["busy"]?.boolValue ?? false,
            taskID: json["task"]?["id"]?.intValue,
            taskType: json["task"]?["type"]?.stringValue,
            taskStatus: json["task"]?["status"]?.stringValue,
            sessionID: json["session_id"]?.stringValue,
            isolated: json["isolated"]?.boolValue ?? false,
            isolatedReason: json["isolated_reason"]?.stringValue,
            trusted: json["trusted"]?.boolValue,
            ancestorProblems: json["ancestor_problems"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
    }

    /// Whether the slot directory is missing (install-profiles.sh has not run).
    public var isMissing: Bool { ancestorProblems.contains { $0.contains("槽位不存在") } }
}

/// One task (`/v1/tasks`, `cli.js status` → `recent_tasks`).
public struct TwinTaskSummary: Sendable, Equatable, Identifiable, Hashable {
    /// Task number.
    public var id: Int
    /// `review`, `research`, `vault`, …
    public var type: String
    /// Status word.
    public var status: String
    /// Initiating person.
    public var initiator: String?
    /// Created.
    public var createdAt: Date?
    /// Finished.
    public var finishedAt: Date?
    /// `pr-review/slot-1` when known.
    public var slot: String?
    /// Claude session id when known.
    public var sessionID: String?
    /// Filtered summary.
    public var summary: String?
    /// Arguments as display text (`repo#number`, `game`).
    public var argsText: String?

    /// Creates a task.
    public init(id: Int, type: String, status: String, initiator: String? = nil, createdAt: Date? = nil, finishedAt: Date? = nil, slot: String? = nil, sessionID: String? = nil, summary: String? = nil, argsText: String? = nil) {
        self.id = id
        self.type = type
        self.status = status
        self.initiator = initiator
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.slot = slot
        self.sessionID = sessionID
        self.summary = summary
        self.argsText = argsText
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.intValue else { return nil }
        var argsText: String?
        if let repo = json["args"]?["repo"]?.stringValue {
            argsText = repo + (json["args"]?["number"]?.intValue.map { "#\($0)" } ?? "")
        } else if let game = json["args"]?["game"]?.stringValue {
            argsText = game
        }
        self.init(
            id: id,
            type: json["type"]?.stringValue ?? "?",
            status: json["status"]?.stringValue ?? "?",
            initiator: json["initiator"]?.stringValue,
            createdAt: json["created_at"]?.dateValue,
            finishedAt: json["finished_at"]?.dateValue,
            slot: json["slot"]?.stringValue,
            sessionID: json["session_id"]?.stringValue,
            summary: json["summary"]?.stringValue,
            argsText: argsText
        )
    }

    /// Fills slot and session id from another view of the same task.
    public func merging(_ other: TwinTaskSummary?) -> TwinTaskSummary {
        guard let other, other.id == id else { return self }
        var copy = self
        copy.slot = slot ?? other.slot
        copy.sessionID = sessionID ?? other.sessionID
        return copy
    }

    /// Where Claude Code keeps this task's transcript, derived from the slot path and session id.
    ///
    /// Claude Code stores a session as `~/.claude/projects/<cwd with every non-alphanumeric
    /// character replaced by "-">/<session id>.jsonl`. Display only; the app never opens it.
    public func transcriptPath(runtimeDir: String, home: String) -> String? {
        guard let slot, let sessionID, sessionID.range(of: #"^[0-9a-fA-F-]{36}$"#, options: .regularExpression) != nil else { return nil }
        let cwd = runtimeDir + "/profiles/" + slot
        let escaped = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return home + "/.claude/projects/" + escaped + "/" + sessionID + ".jsonl"
    }
}

/// One audit row (`/v1/audit`).
public struct TwinAuditRow: Sendable, Equatable, Identifiable, Hashable {
    /// Row id.
    public var id: Int
    /// When.
    public var timestamp: Date?
    /// Kind, e.g. `inbound`, `command`, `outbound`, `fatal`.
    public var kind: String
    /// Related task.
    public var taskID: Int?
    /// Sender identity.
    public var sender: String?
    /// Command.
    public var command: String?
    /// Filtered content and arguments, joined for display.
    public var content: String?

    init?(json: JSONValue) {
        guard let id = json["id"]?.intValue else { return nil }
        self.id = id
        timestamp = json["ts"]?.dateValue
        kind = json["kind"]?.stringValue ?? "?"
        taskID = json["task_id"]?.intValue
        sender = json["sender"]?.stringValue
        command = json["command"]?.stringValue
        content = [json["args"]?.stringValue, json["content"]?.stringValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        if content?.isEmpty == true { content = nil }
    }
}

/// One page of `/v1/audit`.
public struct TwinAuditPage: Sendable, Equatable {
    /// Rows in id order.
    public var rows: [TwinAuditRow]
    /// Pass as `since_id` for the next page.
    public var nextSinceID: Int
}

/// `cli.js status`: what the app shows when the gatekeeper is stopped.
public struct TwinOfflineStatus: Sendable, Equatable {
    /// Every slot.
    public var slots: [TwinSlotStatus]
    /// Newest tasks first.
    public var recentTasks: [TwinTaskSummary]
    /// The last lines of `state/ALERT` (filtered by the gatekeeper's cli), e.g. why it refused to start.
    public var alertLines: [String]

    /// Field names `cli.js status` may use for the ALERT tail; the first present wins.
    /// TODO(work-twin): keep only the name that lands.
    static let alertFieldNames = ["alerts", "alert_lines", "alerts_tail", "recent_alerts"]

    /// Creates a status.
    public init(slots: [TwinSlotStatus], recentTasks: [TwinTaskSummary], alertLines: [String] = []) {
        self.slots = slots
        self.recentTasks = recentTasks
        self.alertLines = alertLines
    }

    init(json: JSONValue) {
        let alerts = Self.alertFieldNames.lazy.compactMap { json[$0] }.first.map { value -> [String] in
            value.arrayValue?.compactMap(\.stringValue) ?? value["lines"]?.arrayValue?.compactMap(\.stringValue) ?? []
        } ?? []
        self.init(
            slots: json["slots"]?.arrayValue?.compactMap(TwinSlotStatus.init(json:)) ?? [],
            recentTasks: json["recent_tasks"]?.arrayValue?.compactMap(TwinTaskSummary.init(json:)) ?? [],
            alertLines: Array(alerts.suffix(10))
        )
    }
}
