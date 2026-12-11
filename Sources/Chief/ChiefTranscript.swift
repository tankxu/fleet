import CmuxChief
import Foundation

/// One row of Chief's chat.
struct ChiefEntry: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        /// The user's message.
        case user
        /// Chief's reply text.
        case chief
        /// A command Chief ran (`status`: running, done, failed).
        case tool
        /// A command waiting for the user's Allow or Deny (`status`: pending, allowed, denied).
        case approval
        /// Something an agent did (finished, needs input), written by the app.
        case event
        /// A report another agent or script posted with `fleet chief send`.
        case report
        /// A fact Chief saved (`detail`: the fact id, for Undo).
        case memory
        /// A turn failed.
        case error
    }

    var id = UUID()
    var kind: Kind
    var date = Date()
    var text: String
    var detail: String?
    var status: String?
    var toolID: String?
    var approvalID: String?
    var options: [String]?
    /// The workspace an event or report is about (UUID string), for Show.
    var workspaceID: String?
    /// The option the user picked from a reply's choice buttons.
    var choice: String?
    /// Files the user sent with a message.
    var attachments: [ChiefAttachment]?
    /// The task this row belongs to (``ChiefTask/id``), for user messages and the turn's rows.
    var taskID: String?
}

/// Chief's chat and host state on disk, under the Chief home's `state`
/// directory: the transcript (the last ``maxEntries`` rows), the brain's
/// session id (so a relaunch resumes the same Claude Code session) and the
/// workspaces Chief started.
struct ChiefTranscriptStore {
    static let maxEntries = 400

    let directory: URL

    private var transcriptURL: URL { directory.appendingPathComponent("transcript.json") }
    private var hostStateURL: URL { directory.appendingPathComponent("host.json") }
    private var tasksURL: URL { directory.appendingPathComponent("tasks.json") }

    /// The task list survives New Chat and the transcript's row limit.
    func loadTasks() -> ChiefTaskBook {
        guard let data = try? Data(contentsOf: tasksURL),
              let book = try? Self.decoder.decode(ChiefTaskBook.self, from: data) else { return ChiefTaskBook() }
        return book
    }

    func saveTasks(_ book: ChiefTaskBook) {
        guard let data = try? Self.encoder.encode(book) else { return }
        write(data, to: tasksURL)
    }

    /// What survives a relaunch besides the transcript.
    struct HostState: Codable, Equatable {
        var brainSession: String?
        var brainHarness: String?
        /// Workspace UUID → what Chief started there.
        var started: [String: StartedWorkspace] = [:]
    }

    struct StartedWorkspace: Codable, Equatable {
        var agent: String
        var task: String
        var kind: String
        var date: Date
    }

    func loadEntries() -> [ChiefEntry] {
        guard let data = try? Data(contentsOf: transcriptURL),
              let entries = try? Self.decoder.decode([ChiefEntry].self, from: data) else { return [] }
        // A turn cut short by a quit leaves running tools and open cards: close them.
        return entries.map { entry in
            var entry = entry
            if entry.kind == .tool, entry.status == "running" { entry.status = "failed" }
            if entry.kind == .approval, entry.status == "pending" { entry.status = "expired" }
            return entry
        }
    }

    func saveEntries(_ entries: [ChiefEntry]) {
        let kept = Array(entries.suffix(Self.maxEntries))
        guard let data = try? Self.encoder.encode(kept) else { return }
        write(data, to: transcriptURL)
    }

    func loadHostState() -> HostState {
        guard let data = try? Data(contentsOf: hostStateURL),
              let state = try? Self.decoder.decode(HostState.self, from: data) else { return HostState() }
        return state
    }

    func saveHostState(_ state: HostState) {
        guard let data = try? Self.encoder.encode(state) else { return }
        write(data, to: hostStateURL)
    }

    private func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
