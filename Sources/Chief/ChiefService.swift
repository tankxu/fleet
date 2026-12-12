import AppKit
import CmuxChief
import CmuxSettings
import Combine
import Foundation

/// Fleet's Chief: one long-lived conversation with the user's own Claude
/// Code (or Codex), which drives the app through the `fleet` CLI.
///
/// The service owns the chat, the brain process, approvals, the turn queue
/// and the feed of agent events. Each turn's user text is prefixed with a
/// `<fleet-state>` block (every workspace, every agent's state and last
/// message) and the `<fleet-events>` since the previous turn, so the model
/// sees progress without spending a tool call. Agent state changes come from
/// the app's own lifecycle records; nothing polls a terminal.
@MainActor
final class ChiefService: ObservableObject {
    static let shared = ChiefService()

    /// Posted by `Workspace.setAgentLifecycle` when an agent's state changes.
    /// userInfo: `workspaceID` (UUID), `panelID` (UUID), `key`, `old`, `new` (raw states).
    static let agentLifecycleDidChange = Notification.Name("fleet.chief.agentLifecycleDidChange")

    static let conversation: ConversationID = "main"

    @Published private(set) var entries: [ChiefEntry] = []
    /// The reply being written right now.
    @Published private(set) var draft = ""
    @Published private(set) var isRunning = false
    /// Every request the user made, with its timeline (``ChiefTaskBook``).
    @Published private(set) var taskBook = ChiefTaskBook()
    /// The task of the turn running now: what Chief does meanwhile belongs to it.
    private var runningTaskID: String?
    /// Rows added while the window was hidden.
    @Published private(set) var unreadCount = 0 {
        didSet { ChiefUnreadIndicator.shared.update(count: unreadCount, newest: newestUnread) }
    }
    /// The newest row counted in ``unreadCount``, for the board badge's preview.
    private var newestUnread: ChiefEntry?
    /// Whether the window is on screen (set by the panel controller).
    var isVisible = false {
        didSet { if isVisible { unreadCount = 0 } }
    }

    let home: ChiefHome
    let memory: ChiefMemory
    /// Files the user sends with messages (from this window or a phone).
    let attachmentStore: ChiefAttachmentStore
    /// Phone uploads waiting for the message that sends them, by attachment id.
    private var uploadedAttachments: [String: ChiefAttachment] = [:]
    private var pruneTask: Task<Void, Never>?
    private let store: ChiefTranscriptStore
    private let allowRules = ChiefAllowRules()
    private let freshness = ChiefMemoryFreshness()
    private var hostState: ChiefTranscriptStore.HostState
    private var brain: (any ChiefBrain)?
    private var brainSignature: String?
    private var turnTask: Task<Void, Never>?
    private var queue: [PendingTurn] = []
    /// Events since the last turn, for `<fleet-events>`.
    private var pendingEvents: [FleetChiefState.Event] = []
    /// Which agent events become chat rows (dedupe and rate limit).
    private var eventThrottle = ChiefEventThrottle()
    private var briefTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var started = false

    private struct PendingTurn {
        var text: String
        /// Shown as a user bubble (false for automatic briefs and reports).
        var visible: Bool
        /// Files sent with the message: images go to the model, every path rides in the text.
        var attachments: [ChiefAttachment] = []
        /// The task the turn works on, if any.
        var taskID: String?
    }

    private init() {
        ChiefSettings.registerDefaults()
        home = ChiefHome.resolve()
        try? home.createDirectories()
        memory = ChiefMemory(paths: ChiefMemoryPaths(home: home))
        attachmentStore = ChiefAttachmentStore(directory: home.attachmentsDirectory)
        try? memory.ensureDefaults()
        store = ChiefTranscriptStore(directory: home.stateDirectory)
        hostState = store.loadHostState()
        entries = store.loadEntries()
        taskBook = store.loadTasks()
        allowRules.load(home)
    }

    /// Starts listening for agent events and settings changes. Idempotent.
    func start() {
        guard !started else { return }
        started = true
        observers.append(NotificationCenter.default.addObserver(
            forName: Self.agentLifecycleDidChange, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.agentLifecycleChanged(note) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsMayHaveChanged() }
        })
        ChiefGlobalHotKey.shared.refresh()
        // Attachments expire after 30 days or past 2 GB in total: check at launch and daily.
        let attachmentStore = attachmentStore
        pruneTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                attachmentStore.prune()
                try? await Task.sleep(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
            }
        }
    }

    // MARK: Sending

    /// Sends the user's message with any attachments; queued while a turn runs.
    ///
    /// A typed message opens a task; `continuing` (a picked choice) adds to that task instead.
    func send(_ rawText: String, attachments: [ChiefAttachment] = [], continuing taskID: String? = nil) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        let now = Date()
        let task: String
        if let taskID, taskBook.task(taskID) != nil {
            task = taskID
            mutateTasks { $0.record(ChiefTaskEvent(date: now, kind: .answered, text: text), in: taskID) }
        } else {
            let request = text.isEmpty ? attachments.map(\.name).joined(separator: ", ") : text
            var opened = ""
            mutateTasks { opened = $0.open(request: request, date: now).id }
            task = opened
        }
        append(ChiefEntry(kind: .user, text: text, attachments: attachments.isEmpty ? nil : attachments, taskID: task))
        enqueue(PendingTurn(text: text, visible: true, attachments: attachments, taskID: task))
    }

    // MARK: Attachments

    /// Stores one chunk of a phone upload; the final chunk becomes an attachment
    /// that a later `mobile.chief.send` names by id.
    func receiveUploadChunk(uploadID: String, offset: Int64, data: Data, final: Bool,
                            name: String) throws -> (received: Int64, attachment: ChiefAttachment?) {
        let received = try attachmentStore.appendUploadChunk(uploadID: uploadID, offset: offset, data: data)
        guard final else { return (received, nil) }
        let attachment = try attachmentStore.finishUpload(uploadID: uploadID, name: name)
        uploadedAttachments[attachment.id] = attachment
        return (received, attachment)
    }

    /// Takes a phone upload for the message being sent.
    func takeUploadedAttachment(id: String) -> ChiefAttachment? {
        uploadedAttachments.removeValue(forKey: id)
    }

    /// An attachment by id, from a pending upload or the chat.
    func attachment(id: String) -> ChiefAttachment? {
        if let pending = uploadedAttachments[id] { return pending }
        for entry in entries.reversed() {
            if let found = entry.attachments?.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    /// A report from an agent or script (`fleet chief send`): shown, then answered.
    ///
    /// It lands on the timeline of `taskID`, else of the task that last involved
    /// the sender's workspace, and Chief's answer turn works on that task.
    func receiveReport(_ text: String, from: String?, workspaceID: String? = nil, taskID: String? = nil) {
        let sender = from?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "agent"
        let task = taskID.flatMap { taskBook.task($0) }
            ?? workspaceID.flatMap { taskBook.latestTask(forWorkspace: $0) }
        if let task {
            mutateTasks {
                $0.record(ChiefTaskEvent(date: Date(), kind: .report, text: String(text.prefix(2000)),
                                         workspaceID: workspaceID, detail: sender), in: task.id)
            }
        }
        append(ChiefEntry(kind: .report, text: text, detail: sender, workspaceID: workspaceID, taskID: task?.id))
        let label = task.map { "[report from \(sender), task \($0.id)]" } ?? "[report from \(sender)]"
        enqueue(PendingTurn(text: "\(label) \(text)", visible: false, taskID: task?.id))
    }

    // MARK: Tasks

    /// Applies a change to the task book and saves it.
    private func mutateTasks(_ change: (inout ChiefTaskBook) -> Void) {
        change(&taskBook)
        scheduleSave()
    }

    /// Records a step on the running turn's task, if it has one.
    private func recordOnRunningTask(_ kind: ChiefTaskEvent.Kind, _ text: String,
                                     workspaceID: String? = nil, detail: String? = nil) {
        guard let runningTaskID else { return }
        mutateTasks {
            $0.record(ChiefTaskEvent(date: Date(), kind: kind, text: text, workspaceID: workspaceID, detail: detail),
                      in: runningTaskID)
        }
    }

    /// Chief typed into an agent (`fleet chief tell`).
    func noteTold(workspaceID: String, text: String) {
        let title = UUID(uuidString: workspaceID).flatMap { ChiefFleetSnapshot.workspace(id: $0)?.0.title }
        recordOnRunningTask(.told, FleetChiefState.oneLine(text, limit: 300), workspaceID: workspaceID, detail: title)
    }

    /// The user changed a task's status from the Tasks tab (or a phone).
    func setTaskStatus(_ id: String, _ status: ChiefTask.Status) {
        _ = taskCommand(action: "status", id: id, text: nil, target: status.rawValue)
    }

    /// `fleet chief task …`: Chief names, closes, merges and annotates tasks.
    ///
    /// - Returns: The changed task, or an error message for the CLI.
    func taskCommand(action: String, id: String?, text: String?, target: String?) -> Result<ChiefTask?, ChiefTaskCommandError> {
        let now = Date()
        guard action != "list" else { return .success(nil) }
        guard let id, let task = taskBook.task(id) else { return .failure(.notFound(id ?? "")) }
        var ok = true
        switch action {
        case "title":
            mutateTasks { ok = $0.setTitle(text ?? "", of: task.id, date: now) }
        case "done", "fail", "dismiss", "status":
            let status: ChiefTask.Status
            switch action {
            case "done": status = .done
            case "fail": status = .failed
            case "dismiss": status = .dismissed
            default:
                guard let raw = target, let parsed = ChiefTask.Status(rawValue: raw), parsed != .merged else {
                    return .failure(.invalid("status must be running, waiting, done, failed or dismissed"))
                }
                status = parsed
            }
            mutateTasks { ok = $0.setStatus(status, of: task.id, result: text, date: now) }
        case "merge":
            guard let target, taskBook.task(target) != nil else { return .failure(.notFound(target ?? "")) }
            mutateTasks { ok = $0.merge(task.id, into: target, date: now) }
            if ok, runningTaskID == task.id { runningTaskID = taskBook.task(target)?.id }
            return ok ? .success(taskBook.task(target)) : .failure(.invalid("cannot merge a task into itself"))
        case "note":
            guard let text, !text.isEmpty else { return .failure(.invalid("note text is required")) }
            mutateTasks { $0.record(ChiefTaskEvent(date: now, kind: .note, text: String(text.prefix(2000))), in: task.id) }
        default:
            return .failure(.invalid("unknown action \(action)"))
        }
        return ok ? .success(taskBook.task(task.id)) : .failure(.invalid("nothing changed"))
    }

    private func enqueue(_ turn: PendingTurn) {
        queue.append(turn)
        startNextTurnIfIdle()
    }

    private func startNextTurnIfIdle() {
        guard !isRunning, !queue.isEmpty else { return }
        let turn = queue.removeFirst()
        runTurn(turn)
    }

    private func runTurn(_ turn: PendingTurn) {
        let brain = currentBrain()
        isRunning = true
        draft = ""
        runningTaskID = turn.taskID
        let freshSession = hostState.brainSession == nil
        let resumeSession = hostState.brainSession
        let state = FleetChiefState(
            workspaces: ChiefFleetSnapshot.workspaces(startedByChief: Set(hostState.started.keys)),
            events: pendingEvents
        ).render()
        pendingEvents = []
        let tasks = taskBook.render(currentTaskID: turn.taskID, workspaceRefs: taskWorkspaceRefs(), now: Date())
        let systemPrompt = systemPrompt()
        let workingDirectory = workingDirectory()
        let environment = brainEnvironment()
        let memory = memory
        let freshness = freshness
        turnTask = Task { [weak self] in
            // The system prompt reaches a session only when it starts; later memory edits ride along here.
            let preamble = await freshness.preamble(for: Self.conversation, freshSession: freshSession,
                                                    current: ChiefMemoryState(memory: memory))
            let attachmentNote = ChiefAttachmentText.note(for: turn.attachments)
            let text = [preamble, state, tasks, turn.text.nilIfEmpty, attachmentNote].compactMap { $0 }
                .joined(separator: "\n\n")
            // Images go to the model as images; a file pruned meanwhile is skipped.
            let imagePaths = turn.attachments
                .filter { $0.kind == .image && FileManager.default.fileExists(atPath: $0.path) }
                .map { URL(fileURLWithPath: $0.path) }
            let request = ChiefTurnRequest(
                conversation: Self.conversation,
                resumeSession: resumeSession,
                userText: text,
                attachmentPaths: imagePaths,
                replyContext: nil,
                systemPrompt: systemPrompt,
                workingDirectory: workingDirectory,
                environment: environment
            )
            do {
                for try await event in brain.run(request) {
                    guard let self else { return }
                    self.handle(event)
                }
            } catch {
                self?.handle(.failed(String(describing: error)))
            }
            self?.turnEnded()
        }
    }

    private func handle(_ event: ChiefTurnEvent) {
        switch event {
        case .session(let id):
            if hostState.brainSession != id {
                hostState.brainSession = id
                hostState.brainHarness = ChiefSettings.harness
                store.saveHostState(hostState)
            }
        case .textDelta(let text):
            draft += text
        case .textSegmentEnd:
            flushDraft()
        case let .toolStarted(id, title, detail):
            flushDraft()
            append(ChiefEntry(kind: .tool, text: title, detail: detail, status: "running", toolID: id), countsAsUnread: false)
        case let .toolFinished(id, ok, _):
            if let index = entries.lastIndex(where: { $0.kind == .tool && $0.toolID == id }) {
                entries[index].status = ok ? "done" : "failed"
                scheduleSave()
            }
        case let .approvalRequested(id, prompt, options):
            flushDraft()
            append(ChiefEntry(kind: .approval, text: prompt, status: "pending", approvalID: id, options: options))
            recordOnRunningTask(.decision, prompt)
            // A card waits for the user: put the window in front of them.
            ChiefPanelController.shared.show(activate: false)
        case .usage:
            break
        case .finished:
            flushDraft()
        case .failed(let message):
            flushDraft()
            append(ChiefEntry(kind: .error, text: message))
        }
    }

    private func flushDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        guard !text.isEmpty else { return }
        append(ChiefEntry(kind: .chief, text: text))
        let options = ChiefChoices.parse(text).options
        if !options.isEmpty {
            recordOnRunningTask(.decision, options.joined(separator: " / "))
        }
    }

    private func turnEnded() {
        flushDraft()
        turnTask = nil
        isRunning = false
        runningTaskID = nil
        // Approvals of a finished turn can no longer be answered.
        for index in entries.indices where entries[index].kind == .approval && entries[index].status == "pending" {
            entries[index].status = "expired"
        }
        scheduleSave()
        // Chief spoke up on its own (an agent finished, a report came in). It no
        // longer pops the window over the user's work: the rows count as unread
        // and the board's Chief badge shows them. Approval cards still come
        // forward, because they wait on the user.
        startNextTurnIfIdle()
    }

    // MARK: Approvals, Stop, reset

    /// Answers an approval card. `choice` is "Allow", "Deny" or the card's
    /// Always Allow option, which saves its rule and allows.
    func answer(_ entryID: UUID, choice: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }),
              entries[index].kind == .approval, entries[index].status == "pending",
              let approvalID = entries[index].approvalID else { return }
        var allow = choice.caseInsensitiveCompare("Allow") == .orderedSame
        if ChiefAllowRules.isAlwaysOption(choice),
           let rule = ChiefAllowRules.rule(inOptions: [choice]) {
            _ = try? allowRules.add(rule: rule)
            allow = true
        }
        entries[index].status = allow ? "allowed" : "denied"
        if let taskID = entries[index].taskID {
            mutateTasks { $0.record(ChiefTaskEvent(date: Date(), kind: .answered, text: allow ? "Allow" : "Deny"), in: taskID) }
        }
        scheduleSave()
        let brain = brain
        Task { await brain?.respond(toApproval: approvalID, choice: allow ? "Allow" : "Deny", conversation: Self.conversation) }
    }

    /// Stops the running turn and drops queued ones.
    func stop() {
        queue.removeAll()
        guard isRunning else { return }
        let brain = brain
        let task = turnTask
        Task {
            await brain?.interrupt(conversation: Self.conversation)
            task?.cancel()
        }
    }

    /// Starts over: a new Claude Code session and an empty chat.
    func newConversation() {
        stop()
        let old = brain
        brain = nil
        brainSignature = nil
        Task { await old?.shutdown() }
        hostState.brainSession = nil
        store.saveHostState(hostState)
        Task { await freshness.reset(Self.conversation) }
        entries = []
        draft = ""
        pendingEvents = []
        scheduleSave()
    }

    func shutdown() {
        let old = brain
        brain = nil
        Task { await old?.shutdown() }
        saveNow()
    }

    // MARK: Brain

    private func currentBrain() -> any ChiefBrain {
        let signature = brainSettingsSignature()
        if let brain, brainSignature == signature { return brain }
        if let old = brain { Task { await old.shutdown() } }
        let harness = ChiefHarness(lenient: ChiefSettings.harness)
        if hostState.brainHarness != nil, hostState.brainHarness != harness.rawValue {
            // A session id of one CLI means nothing to the other.
            hostState.brainSession = nil
            store.saveHostState(hostState)
        }
        let made = harness.makeBrain(
            model: ChiefSettings.model,
            effort: ChiefSettings.effort,
            dangerouslySkipPermissions: ChiefSettings.bypassPermissions,
            allowRules: allowRules
        )
        brain = made
        brainSignature = signature
        return made
    }

    private func brainSettingsSignature() -> String {
        [ChiefSettings.harness, ChiefSettings.model, ChiefSettings.effort, String(ChiefSettings.bypassPermissions)]
            .joined(separator: "|")
    }

    private func settingsMayHaveChanged() {
        ChiefGlobalHotKey.shared.refresh()
        // A running turn keeps its brain; the next turn picks up new settings.
        guard !isRunning, brain != nil, brainSignature != brainSettingsSignature() else { return }
        let old = brain
        brain = nil
        brainSignature = nil
        Task { await old?.shutdown() }
    }

    var harnessDisplayName: String { ChiefHarness(lenient: ChiefSettings.harness).displayName }

    private func systemPrompt() -> String {
        let harness = ChiefHarness(lenient: ChiefSettings.harness)
        var context = FleetChiefPromptContext(
            projects: projects(),
            harness: harness.displayName,
            model: ChiefSettings.model.nilIfEmpty ?? harness.defaultModel,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            userLanguage: Locale.preferredLanguages.first,
            bypassPermissions: ChiefSettings.bypassPermissions
        )
        context.apply(memory.snapshot())
        return FleetChiefPrompt(context: context).build()
    }

    private func workingDirectory() -> URL {
        let directory = home.root.appendingPathComponent("workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func brainEnvironment() -> [String: String] {
        let socketPath = TerminalController.shared.activeSocketPath(preferredPath: SocketControlSettings.socketPath())
        var environment: [String: String] = [
            "CMUX_SOCKET_PATH": socketPath,
            "CMUX_SOCKET": socketPath,
            "CMUX_CHIEF_TURN": "1",
            "CMUX_CHIEF_HOME": home.root.path,
        ]
        let base = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if let bin = Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true) {
            environment["PATH"] = bin.path + ":" + base + ":/opt/homebrew/bin:/usr/local/bin"
            let cli = bin.appendingPathComponent("fleet")
            if FileManager.default.isExecutableFile(atPath: cli.path) {
                environment["CMUX_BUNDLED_CLI_PATH"] = cli.path
            }
        }
        return environment
    }

    // MARK: Projects and started workspaces

    func projects() -> [FleetChiefProject] {
        ChiefFleetSnapshot.projects(roots: ChiefSettings.projectRoots)
    }

    /// Records a workspace Chief started or resumed (`fleet chief tell` may type into it).
    func noteStarted(workspaceID: String, agent: String, task: String, kind: String) {
        hostState.started[workspaceID] = .init(agent: agent, task: task, kind: kind, date: Date())
        let title = UUID(uuidString: workspaceID).flatMap { ChiefFleetSnapshot.workspace(id: $0)?.0.title }
        recordOnRunningTask(.dispatched, "\(agent): \(FleetChiefState.oneLine(task, limit: 300))",
                            workspaceID: workspaceID, detail: title)
        // Forget workspaces that no longer exist.
        let open = Set(ChiefFleetSnapshot.tabManagers().flatMap { $0.tabs.map(\.id.uuidString) })
        hostState.started = hostState.started.filter { open.contains($0.key) || $0.key == workspaceID }
        store.saveHostState(hostState)
    }

    func isStartedByChief(_ workspaceID: UUID) -> Bool {
        hostState.started[workspaceID.uuidString] != nil
    }

    var startedWorkspaceIDs: Set<String> { Set(hostState.started.keys) }

    // MARK: Memory rows

    func rememberFact(_ text: String) throws -> ChiefMemoryFact {
        let fact = try memory.add(text, source: "chief")
        append(ChiefEntry(kind: .memory, text: fact.text, detail: fact.id), countsAsUnread: false)
        return fact
    }

    /// Undo of a memory row.
    /// The user picked one of a reply's choice buttons: remember which, so the
    /// buttons show it, and send its text as the user's next message.
    func choose(entryID: UUID, option: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }),
              entries[index].kind == .chief, entries[index].choice == nil else { return }
        entries[index].choice = option
        send(option, continuing: entries[index].taskID)
    }

    func forgetFact(entryID: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }), let id = entries[index].detail else { return }
        _ = try? memory.forget(id)
        entries[index].status = "forgotten"
        scheduleSave()
    }

    // MARK: Agent events

    private func agentLifecycleChanged(_ note: Notification) {
        guard let info = note.userInfo,
              let workspaceID = info["workspaceID"] as? UUID,
              let newRaw = info["new"] as? String,
              let new = AgentHibernationLifecycleState(rawValue: newRaw) else { return }
        let old = (info["old"] as? String).flatMap(AgentHibernationLifecycleState.init(rawValue:))
        let kind: String
        switch (old, new) {
        case (.running?, .idle): kind = "finished"
        case (_, .needsInput) where old != .needsInput: kind = "needs-input"
        case (nil, .running), (.idle?, .running), (.unknown?, .running): kind = "started"
        default: return
        }
        // The hooks write the agent's last message around the same moment; read it a beat later.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            self?.recordEvent(kind: kind, workspaceID: workspaceID, panelID: info["panelID"] as? UUID)
        }
    }

    private func recordEvent(kind: String, workspaceID: UUID, panelID: UUID?) {
        guard let (workspace, _) = ChiefFleetSnapshot.workspace(id: workspaceID) else { return }
        let ref = TerminalController.shared.v2WorkspaceRefs(for: [workspaceID])[workspaceID]
        let session = panelID.flatMap { SharedLiveAgentIndex.shared.snapshot(workspaceId: workspaceID, panelId: $0)?.sessionId }
        let message = session.flatMap { ChiefHookSessionMessages.shared.lastMessages()[$0] }
            ?? TerminalNotificationStore.shared.latestNotification(forTabId: workspaceID).map(\.body)
        let event = FleetChiefState.Event(date: Date(), kind: kind, workspaceRef: ref, workspaceTitle: workspace.title,
                                          text: message)
        pendingEvents.append(event)
        if pendingEvents.count > FleetChiefState.maxEvents * 2 {
            pendingEvents.removeFirst(pendingEvents.count - FleetChiefState.maxEvents * 2)
        }
        // Starts are only context for the model. Finishes and questions become chat rows
        // for the agents Chief started or resumed, and with "report all workspaces" (the
        // default) for the user's own sessions too, throttled so a busy fleet cannot
        // flood the chat; a dropped event still reaches Chief as context.
        let summary = message.map { FleetChiefState.oneLine($0, limit: 200) }
        // The task that started this agent follows its finishes and questions, throttle or not.
        if kind != "started", let task = taskBook.openTask(forWorkspace: workspaceID.uuidString) {
            mutateTasks {
                $0.record(ChiefTaskEvent(date: Date(), kind: kind == "finished" ? .agentFinished : .agentNeedsInput,
                                         text: summary ?? "", workspaceID: workspaceID.uuidString,
                                         detail: workspace.title), in: task.id)
            }
        }
        guard kind != "started",
              isStartedByChief(workspaceID) || ChiefSettings.reportAllWorkspaces else { return }
        guard eventThrottle.admit(workspaceID: workspaceID.uuidString, kind: kind, text: summary ?? "") else { return }
        // A turn's end often reports both "finished" and "needs-input": one row per turn.
        if let last = entries.last, last.kind == .event, last.workspaceID == workspaceID.uuidString,
           Date().timeIntervalSince(last.date) < 5 {
            entries.removeLast()
        }
        append(ChiefEntry(kind: .event, text: summary ?? "", detail: workspace.title, status: kind,
                          workspaceID: workspaceID.uuidString),
               countsAsUnread: true)
        if ChiefSettings.autoBrief { scheduleBrief() }
    }

    /// A device bridge became ready or needs attention: context for Chief's next turn.
    func deviceBridgeChanged(name: String, state: String, detail: String) {
        pendingEvents.append(FleetChiefState.Event(date: Date(), kind: "device-\(state)", workspaceRef: nil,
                                                   workspaceTitle: name, text: detail.isEmpty ? nil : detail))
        if pendingEvents.count > FleetChiefState.maxEvents * 2 {
            pendingEvents.removeFirst(pendingEvents.count - FleetChiefState.maxEvents * 2)
        }
    }

    /// After agents Chief started finish or ask something, let Chief tell the
    /// user what happened (once per burst of events).
    private func scheduleBrief() {
        briefTask?.cancel()
        briefTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            guard !self.queue.contains(where: { !$0.visible && $0.text.hasPrefix("[fleet]") }) else { return }
            self.enqueue(PendingTurn(
                text: "[fleet] Agents changed state (see <fleet-events>). In one or two sentences, tell the user what finished or what is waiting for them, and the next step if any. Don't run commands unless something failed.",
                visible: false
            ))
        }
    }

    // MARK: Rows and persistence

    private func append(_ entry: ChiefEntry, countsAsUnread: Bool = true) {
        var entry = entry
        if entry.taskID == nil, let runningTaskID, [.chief, .tool, .approval, .error].contains(entry.kind) {
            entry.taskID = runningTaskID
        }
        entries.append(entry)
        if entries.count > ChiefTranscriptStore.maxEntries + 100 {
            entries.removeFirst(entries.count - ChiefTranscriptStore.maxEntries)
        }
        if countsAsUnread, !isVisible, entry.kind != .user {
            newestUnread = entry
            unreadCount += 1
        }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        store.saveEntries(entries)
        store.saveTasks(taskBook)
    }

    /// `workspace:N` handles for the workspaces open tasks involve, for `<fleet-tasks>`.
    private func taskWorkspaceRefs() -> [String: String] {
        let ids = taskBook.openTasks.flatMap(\.workspaceIDs).compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else { return [:] }
        var refs: [String: String] = [:]
        for (id, ref) in TerminalController.shared.v2WorkspaceRefs(for: ids) {
            refs[id.uuidString] = ref
        }
        return refs
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Why `fleet chief task …` failed.
enum ChiefTaskCommandError: Error {
    case notFound(String)
    case invalid(String)

    var message: String {
        switch self {
        case .notFound(let id): return "No task \(id). Run `fleet chief task list`."
        case .invalid(let reason): return reason
        }
    }
}
