import Foundation

/// One of Chief's tasks as a phone sees it: a request the user made, its
/// status, result and timeline. Mirrors `ChiefTask` on the Mac.
public struct ChiefMobileTask: Codable, Sendable, Equatable, Identifiable {
    /// `T-<number>`.
    public var id: String
    public var title: String
    /// The message that opened the task.
    public var request: String
    /// `running`, `waiting`, `done` or `failed`.
    public var status: String
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    public var result: String?
    /// Open, but untouched for a day: probably finished without Chief closing it.
    public var isStale: Bool
    public var events: [ChiefMobileTaskEvent]

    public init(id: String, title: String, request: String, status: String, createdAt: Date, updatedAt: Date,
                completedAt: Date?, result: String?, isStale: Bool, events: [ChiefMobileTaskEvent]) {
        self.id = id
        self.title = title
        self.request = request
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.result = result
        self.isStale = isStale
        self.events = events
    }

    /// Running or waiting.
    public var isOpen: Bool { status == "running" || status == "waiting" }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case request
        case status
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case completedAt = "completed_at"
        case result
        case isStale = "is_stale"
        case events
    }
}

/// One step on a task's timeline.
public struct ChiefMobileTaskEvent: Codable, Sendable, Equatable {
    public var date: Date
    /// `created`, `userMessage`, `dispatched`, `told`, `report`, `agentFinished`,
    /// `agentNeedsInput`, `decision`, `answered`, `status`, `note`, `merged`.
    public var kind: String
    public var text: String
    public var workspaceID: String?
    /// The workspace's title, or a report's sender.
    public var detail: String?

    public init(date: Date, kind: String, text: String, workspaceID: String?, detail: String?) {
        self.date = date
        self.kind = kind
        self.text = text
        self.workspaceID = workspaceID
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case date
        case kind
        case text
        case workspaceID = "workspace_id"
        case detail
    }
}

/// The task list: the reply to ``ChiefMobileWire/tasksMethod`` and the
/// payload of ``ChiefMobileWire/tasksChangedTopic`` (always the whole list).
public struct ChiefMobileTaskList: Codable, Sendable, Equatable {
    /// Newest first.
    public var tasks: [ChiefMobileTask]

    public init(tasks: [ChiefMobileTask]) {
        self.tasks = tasks
    }
}
