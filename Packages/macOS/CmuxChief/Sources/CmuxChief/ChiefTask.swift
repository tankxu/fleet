public import Foundation

/// One request the user made to Chief, followed from the message to its result.
///
/// The app opens a task for every message the user types. Chief names it,
/// marks it waiting, done or failed, and merges follow-ups into it with
/// `fleet chief task`. Everything Chief does during the task's turns, and
/// every report or agent event from a workspace Chief started for it, lands
/// on its timeline.
public struct ChiefTask: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        /// Chief or its agents are working on it.
        case running
        /// Waiting for the user: an approval card, choice buttons, or an agent's question.
        case waiting
        case done
        case failed
        /// Not a task (small talk, a quick question); hidden from the list.
        case dismissed
        /// Folded into another task.
        case merged

        /// Running or waiting.
        public var isOpen: Bool { self == .running || self == .waiting }
    }

    /// `T-<number>`, short enough for Chief to type.
    public var id: String
    /// A short summary; starts as the request's first line.
    public var title: String
    /// The message that opened the task.
    public var request: String
    public var status: Status
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    /// What came of it, written by Chief when it closes the task.
    public var result: String?
    /// Workspaces (UUID strings) Chief started or messaged for this task.
    public var workspaceIDs: [String]
    /// The task this one was merged into.
    public var mergedInto: String?
    public var events: [ChiefTaskEvent]

    public init(id: String, title: String, request: String, status: Status = .running, createdAt: Date,
                updatedAt: Date? = nil, completedAt: Date? = nil, result: String? = nil,
                workspaceIDs: [String] = [], mergedInto: String? = nil, events: [ChiefTaskEvent] = []) {
        self.id = id
        self.title = title
        self.request = request
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.completedAt = completedAt
        self.result = result
        self.workspaceIDs = workspaceIDs
        self.mergedInto = mergedInto
        self.events = events
    }

    /// An open task with no news for a day: probably finished without Chief closing it.
    public func isStale(now: Date) -> Bool {
        status.isOpen && now.timeIntervalSince(updatedAt) > ChiefTaskBook.staleAfter
    }
}

/// One step on a task's timeline.
public struct ChiefTaskEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The user's message opened the task.
        case created
        /// The user added to it (a follow-up, a picked choice).
        case userMessage
        /// Chief started an agent (`fleet chief dispatch`) or resumed one.
        case dispatched
        /// Chief typed into an agent (`fleet chief tell`).
        case told
        /// An agent or script reported (`fleet chief send`).
        case report
        /// An agent finished its turn.
        case agentFinished
        /// An agent asks for input.
        case agentNeedsInput
        /// Chief needs the user: an approval card or choice buttons.
        case decision
        /// The user answered (approval, choice).
        case answered
        /// Chief changed the status or wrote a note.
        case status
        case note
        /// Another task was merged into this one.
        case merged
    }

    public var date: Date
    public var kind: Kind
    public var text: String
    /// The workspace the step is about (UUID string), for Show.
    public var workspaceID: String?
    /// The workspace's title at the time, or a report's sender.
    public var detail: String?

    public init(date: Date, kind: Kind, text: String, workspaceID: String? = nil, detail: String? = nil) {
        self.date = date
        self.kind = kind
        self.text = text
        self.workspaceID = workspaceID
        self.detail = detail
    }
}

/// Every task, oldest first, with the rules that change them. Value type: the
/// app keeps one, saves it after each change and publishes it to the window
/// and phones.
public struct ChiefTaskBook: Codable, Equatable, Sendable {
    /// Tasks kept (oldest closed ones go first).
    public static let maxTasks = 200
    /// Closed tasks older than this are forgotten.
    public static let maxAge: TimeInterval = 90 * 24 * 60 * 60
    /// Timeline steps kept per task.
    public static let maxEvents = 200
    /// An open task untouched this long shows as possibly finished.
    public static let staleAfter: TimeInterval = 24 * 60 * 60

    public private(set) var tasks: [ChiefTask]
    private var nextNumber: Int

    public init(tasks: [ChiefTask] = [], nextNumber: Int = 1) {
        self.tasks = tasks
        self.nextNumber = max(nextNumber, (tasks.compactMap { Int($0.id.dropFirst(2)) }.max() ?? 0) + 1)
    }

    public func task(_ id: String) -> ChiefTask? {
        tasks.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Tasks shown in a list: everything but dismissed and merged ones, newest first.
    public var visibleTasks: [ChiefTask] {
        tasks.filter { $0.status != .dismissed && $0.status != .merged }.reversed()
    }

    public var openTasks: [ChiefTask] { tasks.filter { $0.status.isOpen } }

    /// The open task that last involved `workspaceID`.
    public func openTask(forWorkspace workspaceID: String) -> ChiefTask? {
        tasks.last { $0.status.isOpen && $0.workspaceIDs.contains(workspaceID) }
    }

    /// The newest task that involved `workspaceID`, open or not (a late report still belongs to it).
    public func latestTask(forWorkspace workspaceID: String) -> ChiefTask? {
        tasks.last { $0.status != .merged && $0.workspaceIDs.contains(workspaceID) }
    }

    // MARK: Changes

    /// Opens a task for a message the user typed.
    @discardableResult
    public mutating func open(request: String, date: Date) -> ChiefTask {
        let id = "T-\(nextNumber)"
        nextNumber += 1
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = ChiefTask(id: id, title: Self.defaultTitle(trimmed), request: String(trimmed.prefix(2000)),
                             createdAt: date,
                             events: [ChiefTaskEvent(date: date, kind: .created, text: String(trimmed.prefix(500)))])
        tasks.append(task)
        trim(now: date)
        return task
    }

    /// Adds a step. Steps that need the user set the task waiting; their answer sets it running again.
    public mutating func record(_ event: ChiefTaskEvent, in id: String) {
        guard let index = index(id) else { return }
        var task = tasks[index]
        task.events.append(event)
        if task.events.count > Self.maxEvents { task.events.removeFirst(task.events.count - Self.maxEvents) }
        task.updatedAt = event.date
        if let workspaceID = event.workspaceID, !task.workspaceIDs.contains(workspaceID),
           event.kind == .dispatched || event.kind == .told {
            task.workspaceIDs.append(workspaceID)
        }
        if task.status.isOpen {
            switch event.kind {
            case .decision, .agentNeedsInput:
                task.status = .waiting
            case .answered, .userMessage, .dispatched, .told:
                task.status = .running
            default:
                break
            }
        }
        tasks[index] = task
    }

    /// Names a task (`fleet chief task title`).
    public mutating func setTitle(_ title: String, of id: String, date: Date) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = index(id), !trimmed.isEmpty else { return false }
        tasks[index].title = String(trimmed.prefix(200))
        tasks[index].updatedAt = date
        return true
    }

    /// Sets a task's status, with the result when it closes it.
    public mutating func setStatus(_ status: ChiefTask.Status, of id: String, result: String?, date: Date) -> Bool {
        guard let index = index(id), status != .merged else { return false }
        var task = tasks[index]
        task.status = status
        task.updatedAt = date
        let trimmed = result?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty { task.result = String(trimmed.prefix(4000)) }
        switch status {
        case .done, .failed:
            task.completedAt = date
        case .running, .waiting:
            task.completedAt = nil
        case .dismissed, .merged:
            break
        }
        if status != .dismissed {
            task.events.append(ChiefTaskEvent(date: date, kind: .status, text: status.rawValue,
                                              detail: trimmed?.isEmpty == false ? trimmed : nil))
        }
        tasks[index] = task
        return true
    }

    /// Folds `source` into `target`: its workspaces and steps move over, and it disappears from the list.
    public mutating func merge(_ source: String, into target: String, date: Date) -> Bool {
        guard let from = index(source), let to = index(target), from != to else { return false }
        let moved = tasks[from]
        tasks[to].workspaceIDs.append(contentsOf: moved.workspaceIDs.filter { !tasks[to].workspaceIDs.contains($0) })
        tasks[to].events.append(ChiefTaskEvent(date: date, kind: .merged, text: moved.request, detail: moved.id))
        tasks[to].events.append(contentsOf: moved.events.filter { $0.kind != .created })
        tasks[to].events.sort { $0.date < $1.date }
        tasks[to].updatedAt = date
        if tasks[to].status.isOpen == false, moved.status.isOpen {
            tasks[to].status = moved.status
            tasks[to].completedAt = nil
        }
        tasks[from].status = .merged
        tasks[from].mergedInto = tasks[to].id
        tasks[from].updatedAt = date
        return true
    }

    // MARK: Prompt

    /// The `<fleet-tasks>` block for Chief's turn: open tasks with their ids and
    /// workspaces, and which task this turn belongs to. Nil when there is nothing to say.
    public func render(currentTaskID: String?, workspaceRefs: [String: String], now: Date) -> String? {
        let open = openTasks
        guard !open.isEmpty || currentTaskID != nil else { return nil }
        var lines = ["<fleet-tasks>"]
        if let currentTaskID, let current = task(currentTaskID) {
            lines.append(current.events.count <= 1
                ? "This message opened task \(current.id). Give it a short title with `fleet chief task title \(current.id) \"…\"`, or `fleet chief task dismiss \(current.id)` if it is not a request (small talk, a quick answer), or `fleet chief task merge \(current.id) <id>` if it continues an open task."
                : "This turn is about task \(current.id).")
        }
        for task in open.suffix(20) {
            let age = Int(now.timeIntervalSince(task.updatedAt) / 60)
            var line = "- \(task.id) [\(task.status.rawValue)] \(task.title) (updated \(age) min ago)"
            let refs = task.workspaceIDs.compactMap { workspaceRefs[$0] }
            if !refs.isEmpty { line += " workspaces: " + refs.joined(separator: ", ") }
            lines.append(line)
        }
        if !open.isEmpty {
            lines.append("When a task is finished, close it with `fleet chief task done <id> \"<result>\"` (or `fail`).")
        }
        lines.append("</fleet-tasks>")
        return lines.joined(separator: "\n")
    }

    // MARK: Helpers

    private func index(_ id: String) -> Int? {
        tasks.firstIndex { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Drops closed tasks past ``maxAge``, then the oldest closed ones past ``maxTasks``.
    mutating func trim(now: Date) {
        tasks.removeAll { !$0.status.isOpen && now.timeIntervalSince($0.updatedAt) > Self.maxAge }
        var excess = tasks.count - Self.maxTasks
        guard excess > 0 else { return }
        tasks.removeAll { task in
            guard excess > 0, !task.status.isOpen else { return false }
            excess -= 1
            return true
        }
    }

    static func defaultTitle(_ request: String) -> String {
        let firstLine = request.split(whereSeparator: \.isNewline).first.map(String.init) ?? request
        return firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : (firstLine.isEmpty ? "…" : firstLine)
    }

    private enum CodingKeys: String, CodingKey {
        case tasks
        case nextNumber
    }
}
