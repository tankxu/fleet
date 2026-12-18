import AppKit
import CmuxChief
import CmuxTwins
import CmuxTwinsUI
import SwiftUI
import UniformTypeIdentifiers

/// The Chief window's content: header, chat and text box.
struct ChiefPanelView: View {
    @ObservedObject var service: ChiefService
    let controller: ChiefPanelController
    /// The Twins page's model (owned by the controller).
    let twins: TwinsAdminModel

    @State private var text = ""
    @State private var composerHeight = ChiefComposer.minHeight
    @State private var composerClearToken = 0
    @State private var showsSettings = false
    @State private var tab: Tab = .chat

    private enum Tab: Hashable {
        case chat
        case tasks
        case twins
    }
    /// Files waiting to go with the next message.
    @State private var attachments: [ChiefAttachment] = []
    @State private var attachmentError: String?
    @State private var isImporting = false
    @State private var isDropTargeted = false
    @AppStorage(ChiefSettings.pinnedKey) private var pinned = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch tab {
            case .chat:
                transcript
                Divider()
                composer
            case .tasks:
                ChiefTasksView(
                    tasks: service.taskBook.visibleTasks,
                    show: { [weak controller] workspaceID in controller?.showWorkspace(workspaceID) },
                    setStatus: { [weak service] id, status in service?.setTaskStatus(id, status) }
                )
            case .twins:
                TwinsAdminView(model: twins)
            }
        }
        .background(.regularMaterial)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            Task { @MainActor in addSources(await ChiefAttachmentImport.sources(from: providers)) }
            return true
        }
        // The panel's title bar is hidden; the header sits where it would be.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: ChiefPanelController.minimumSize.width, minHeight: ChiefPanelController.minimumSize.height)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ChiefBadge(isWorking: service.isRunning)
            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: "chief.title", defaultValue: "Chief"))
                    .font(ChiefType.title)
                Text(service.isRunning
                     ? String(localized: "chief.status.working", defaultValue: "Working…")
                     : service.harnessDisplayName)
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // The icon buttons sit closer together than the badge and title.
            HStack(spacing: 6) {
                // A toggle rather than a tab bar, which cost a row of height.
                ChiefHeaderButton(symbol: "checklist",
                                  help: String(localized: "chief.tab.tasks", defaultValue: "Tasks"),
                                  isOn: tab == .tasks) {
                    tab = tab == .tasks ? .chat : .tasks
                }
                ChiefHeaderButton(symbol: "person.2",
                                  help: String(localized: "chief.tab.twins", defaultValue: "Twins"),
                                  isOn: tab == .twins) {
                    tab = tab == .twins ? .chat : .twins
                    // Six tabs and the wizard need more room than the chat's default 380 pt.
                    if tab == .twins { controller.ensureMinimumContentSize(NSSize(width: 460, height: 620)) }
                }
                ChiefHeaderButton(symbol: "square.and.pencil",
                                  help: String(localized: "chief.button.newChat", defaultValue: "New Chat")) {
                    service.newConversation()
                }
                ChiefHeaderButton(symbol: pinned ? "pin.fill" : "pin",
                                  help: pinned
                                      ? String(localized: "chief.button.unpin", defaultValue: "Unpin (stop staying in front)")
                                      : String(localized: "chief.button.pin", defaultValue: "Pin (stay in front of every app and Space)"),
                                  isOn: pinned) {
                    controller.setPinned(!pinned)
                }
                ChiefHeaderButton(symbol: "gearshape",
                                  help: String(localized: "chief.button.settings", defaultValue: "Chief Settings")) {
                    showsSettings.toggle()
                }
                .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                    ChiefSettingsView(memoryDirectory: service.memory.paths.directory,
                                      instructionsFile: service.memory.paths.instructions)
                }
                ChiefHeaderButton(symbol: "xmark",
                                  help: String(localized: "chief.button.hide", defaultValue: "Hide (Esc)")) {
                    controller.hide()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: Transcript

    private var transcript: some View {
        let actions = ChiefRowActions(
            answer: { [weak service] id, choice in service?.answer(id, choice: choice) },
            show: { [weak controller] workspaceID in controller?.showWorkspace(workspaceID) },
            forget: { [weak service] id in service?.forgetFact(entryID: id) },
            choose: { [weak service] id, option in service?.choose(entryID: id, option: option) }
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if service.entries.isEmpty, service.draft.isEmpty {
                        ChiefEmptyState()
                    }
                    // Choice buttons close once the user has written anything after them.
                    let lastUserIndex = service.entries.lastIndex { $0.kind == .user } ?? -1
                    ForEach(Array(service.entries.enumerated()), id: \.element.id) { index, entry in
                        ChiefRow(entry: entry, isAnswered: index < lastUserIndex, actions: actions)
                            .id(entry.id)
                    }
                    if service.isRunning {
                        ChiefDraftRow(text: service.draft)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(14)
            }
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            // The last row's id, not the count: the count stays put once old rows are trimmed.
            .onChange(of: service.entries.last?.id) { _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: service.draft) { _ in
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }

    private static let bottomID = "chief.bottom"

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty || isImporting {
                ChiefAttachmentTray(attachments: attachments, isImporting: isImporting) { id in
                    attachments.removeAll { $0.id == id }
                }
            }
            if let attachmentError {
                Text(attachmentError)
                    .font(ChiefType.meta)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            composerRow
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: pickFiles) {
                // Neutral, in the same box as the send arrow so both center alike.
                Image(systemName: "paperclip")
                    .font(.system(size: 14, weight: .light))
                    .frame(width: Self.composerButtonSide, height: Self.composerButtonSide)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(String(localized: "chief.attachment.add", defaultValue: "Attach Files or Images…"))
            ChiefComposer(
                text: $text,
                height: $composerHeight,
                placeholder: String(localized: "chief.composer.placeholder", defaultValue: "Ask Chief to start, resume or check on agents…"),
                focusRequests: controller.focusRequests.eraseToAnyPublisher(),
                onSubmit: submit,
                onEscape: { [weak controller] in controller?.hide() },
                clearToken: composerClearToken,
                onPasteAttachments: { pasteboard in
                    let sources = ChiefAttachmentImport.sources(from: pasteboard)
                    guard !sources.isEmpty else { return false }
                    addSources(sources)
                    return true
                }
            )
            .frame(height: composerHeight)
            if service.isRunning, text.isEmpty, attachments.isEmpty {
                Button {
                    service.stop()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.composerButtonSide, height: Self.composerButtonSide)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "chief.button.stop", defaultValue: "Stop"))
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.composerButtonSide, height: Self.composerButtonSide)
                }
                .buttonStyle(.borderless)
                .disabled(!canSend)
                .help(String(localized: "chief.button.send", defaultValue: "Send"))
            }
        }
    }

    /// The send and stop arrows' size; the paperclip takes the same box.
    private static let composerButtonSide: CGFloat = 24

    private var canSend: Bool {
        !isImporting && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private func submit() {
        guard canSend else { return }
        let message = text
        let sending = attachments
        text = ""
        composerClearToken += 1
        attachments = []
        attachmentError = nil
        composerHeight = ChiefComposer.minHeight
        service.send(message, attachments: sending)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = String(localized: "chief.attachment.attach", defaultValue: "Attach")
        guard panel.runModal() == .OK else { return }
        addSources(panel.urls.map { .file($0) })
    }

    /// Copies files into Chief's attachments folder and adds them to the next message.
    private func addSources(_ sources: [ChiefAttachmentSource]) {
        guard !sources.isEmpty else { return }
        let room = service.attachmentStore.limits.maxPerMessage - attachments.count
        guard room > 0 else {
            attachmentError = ChiefAttachmentError.tooMany(limit: service.attachmentStore.limits.maxPerMessage).description
            return
        }
        let accepted = Array(sources.prefix(room))
        var errors: [String] = []
        if accepted.count < sources.count {
            errors.append(ChiefAttachmentError.tooMany(limit: service.attachmentStore.limits.maxPerMessage).description)
        }
        isImporting = true
        let store = service.attachmentStore
        Task { @MainActor in
            let (made, failed) = await ChiefAttachmentImport.importSources(accepted, into: store)
            attachments.append(contentsOf: made)
            isImporting = false
            let all = errors + failed
            attachmentError = all.isEmpty ? nil : all.joined(separator: "\n")
        }
    }
}

/// What rows can ask the service to do. Rows get closures, never the store.
struct ChiefRowActions {
    var answer: (UUID, String) -> Void
    var show: (String) -> Void
    var forget: (UUID) -> Void
    var choose: (UUID, String) -> Void
}

private struct ChiefEmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "chief.empty.title", defaultValue: "Tell Chief what you want done."))
                .font(ChiefType.title)
            Text(String(
                localized: "chief.empty.body",
                defaultValue: "Chief starts coding agents in their own workspaces, resumes old sessions and tells you when agents finish or need you. Try:"
            ))
            .font(ChiefType.body)
            .foregroundStyle(.secondary)
            ForEach(ChiefEmptyState.examples, id: \.self) { example in
                Text("“\(example)”")
                    .font(ChiefType.body)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    static var examples: [String] {
        [
            String(localized: "chief.empty.example1", defaultValue: "Start a new task in aether"),
            String(localized: "chief.empty.example2", defaultValue: "Resume yesterday's login fix"),
            String(localized: "chief.empty.example3", defaultValue: "What is everyone working on?"),
        ]
    }
}

/// One chat row (a value: the entry and the actions it may take).
private struct ChiefRow: View {
    let entry: ChiefEntry
    /// A later user message exists, so this reply's choice buttons are closed.
    let isAnswered: Bool
    let actions: ChiefRowActions

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    if !entry.text.isEmpty {
                        Text(entry.text)
                            .font(ChiefType.body)
                            .lineSpacing(ChiefType.lineSpacing)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.accentColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    if let attachments = entry.attachments, !attachments.isEmpty {
                        ChiefSentAttachments(attachments: attachments)
                    }
                    ChiefInlineImages(text: entry.text)
                }
            }
        case .chief:
            let parsed = ChiefChoices.parse(entry.text)
            VStack(alignment: .leading, spacing: 8) {
                if !parsed.body.isEmpty {
                    ChiefMessageText(text: parsed.body)
                }
                ChiefInlineImages(text: parsed.body)
                if !parsed.options.isEmpty {
                    ChiefChoiceButtons(
                        options: parsed.options,
                        chosen: entry.choice,
                        isClosed: isAnswered,
                        choose: { option in actions.choose(entry.id, option) }
                    )
                }
            }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            ChiefToolRow(entry: entry)
        case .approval:
            ChiefApprovalRow(entry: entry, answer: actions.answer)
        case .event:
            ChiefEventRow(entry: entry, show: actions.show)
        case .report:
            VStack(alignment: .leading, spacing: 3) {
                Text(String(format: String(localized: "chief.report.from", defaultValue: "From %@"), entry.detail ?? ""))
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
                Text(entry.text)
                    .font(ChiefType.body)
                    .textSelection(.enabled)
                ChiefInlineImages(text: entry.text)
                    .padding(.top, 5)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .memory:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "brain")
                    .foregroundStyle(.secondary)
                Text(String(format: String(localized: "chief.memory.saved", defaultValue: "Chief will remember: %@"), entry.text))
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
                    .strikethrough(entry.status == "forgotten")
                Spacer(minLength: 4)
                if entry.status != "forgotten" {
                    Button(String(localized: "chief.memory.undo", defaultValue: "Undo")) { actions.forget(entry.id) }
                        .buttonStyle(.link)
                        .font(ChiefType.meta)
                }
            }
        case .error:
            Label(entry.text, systemImage: "exclamationmark.triangle")
                .font(ChiefType.body)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}

/// The images a message's text mentions (local paths, image URLs), as thumbnails.
private struct ChiefInlineImages: View {
    let text: String

    var body: some View {
        let references = ChiefImageReferences.extract(from: text)
        if !references.isEmpty {
            ChiefMessageImages(references: references)
        }
    }
}

/// Chief's reply with inline Markdown (code spans, bold, links).
private struct ChiefMessageText: View {
    let text: String

    var body: some View {
        Text(Self.attributed(text))
            .font(ChiefType.body)
            .lineSpacing(ChiefType.lineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct ChiefDraftRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if text.isEmpty {
                ProgressView().controlSize(.small)
                Text(String(localized: "chief.status.thinking", defaultValue: "Thinking…"))
                    .font(ChiefType.body)
                    .foregroundStyle(.secondary)
            } else {
                // A ```choices block turns into buttons once the reply lands.
                ChiefMessageText(text: ChiefChoices.parse(text).body)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ChiefToolRow: View {
    let entry: ChiefEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                switch entry.status {
                case "running": ProgressView().controlSize(.mini)
                case "failed": Image(systemName: "xmark.circle").foregroundStyle(.red)
                default: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.leading, 4)
    }
}

private struct ChiefApprovalRow: View {
    let entry: ChiefEntry
    let answer: (UUID, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "chief.approval.title", defaultValue: "Chief wants to run"), systemImage: "hand.raised")
                .font(ChiefType.emphasis)
            Text(entry.text)
                .font(ChiefType.code)
                .textSelection(.enabled)
                .lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            if entry.status == "pending" {
                HStack(spacing: 8) {
                    Button(String(localized: "chief.approval.allow", defaultValue: "Allow")) { answer(entry.id, "Allow") }
                        .keyboardShortcut(.defaultAction)
                    Button(String(localized: "chief.approval.deny", defaultValue: "Deny")) { answer(entry.id, "Deny") }
                    if let always = (entry.options ?? []).first(where: ChiefAllowRules.isAlwaysOption) {
                        Button(String(
                            format: String(localized: "chief.approval.always", defaultValue: "Always Allow “%@”"),
                            String(always.dropFirst(ChiefAllowRules.alwaysOptionPrefix.count))
                        )) { answer(entry.id, always) }
                    }
                }
                .controlSize(.regular)
            } else {
                Text(statusText)
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var statusText: String {
        switch entry.status {
        case "allowed": return String(localized: "chief.approval.allowed", defaultValue: "Allowed")
        case "denied": return String(localized: "chief.approval.denied", defaultValue: "Denied")
        default: return String(localized: "chief.approval.expired", defaultValue: "Not answered")
        }
    }
}

private struct ChiefEventRow: View {
    let entry: ChiefEntry
    let show: (String) -> Void

    private var needsInput: Bool { entry.status == "needs-input" }
    private var tint: Color { needsInput ? .orange : .green }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: needsInput ? "hand.raised.fill" : "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.detail ?? "")
                        .font(ChiefType.emphasis)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(statusLabel)
                        .font(ChiefType.tag)
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(ChiefType.secondary)
                        .foregroundStyle(.secondary)
                        .lineSpacing(ChiefType.lineSpacing)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 4)
            if let workspaceID = entry.workspaceID {
                Button {
                    show(workspaceID)
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(String(localized: "chief.event.show", defaultValue: "Show"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    private var statusLabel: String {
        needsInput
            ? String(localized: "chief.event.tag.needsInput", defaultValue: "Needs you")
            : String(localized: "chief.event.tag.finished", defaultValue: "Done")
    }
}

/// Chief's type scale: one place, a step above the system's small sizes, since the
/// panel is read at a glance beside a terminal.
enum ChiefType {
    static let title = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 14)
    static let emphasis = Font.system(size: 13.5, weight: .semibold)
    static let secondary = Font.system(size: 13)
    static let meta = Font.system(size: 12)
    static let tag = Font.system(size: 11, weight: .semibold)
    static let code = Font.system(size: 12, design: .monospaced)
    static let lineSpacing: CGFloat = 2.5
}

/// The header's mark: a four-point star in Fleet's accent on a neutral tile that matches
/// the header buttons, so only the star carries color. It breathes while Chief works.
private struct ChiefBadge: View {
    let isWorking: Bool
    @State private var breathing = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            ChiefStar(pinch: 0.12)
                .fill(cmuxAccentColor())
                .frame(width: 14, height: 14)
                .opacity(isWorking && breathing ? 0.4 : 1)
        }
        .frame(width: 26, height: 26)
        .onChange(of: isWorking) { working in
            withAnimation(working ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default) {
                breathing = working
            }
        }
        .onAppear {
            guard isWorking else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathing = true }
        }
    }
}

/// A four-point star with concave sides.
struct ChiefStar: Shape {
    /// How far the sides bow in, as a share of the radius: smaller is a slimmer star.
    var pinch: CGFloat = 0.16

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let pinch = r * self.pinch
        let tips = [CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x + r, y: c.y),
                    CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x - r, y: c.y)]
        let controls = [CGPoint(x: c.x + pinch, y: c.y - pinch), CGPoint(x: c.x + pinch, y: c.y + pinch),
                        CGPoint(x: c.x - pinch, y: c.y + pinch), CGPoint(x: c.x - pinch, y: c.y - pinch)]
        var path = Path()
        path.move(to: tips[0])
        for i in 0..<4 {
            path.addQuadCurve(to: tips[(i + 1) % 4], control: controls[i])
        }
        path.closeSubpath()
        return path
    }
}

/// A header icon button with a hover background and a steady hit area.
private struct ChiefHeaderButton: View {
    let symbol: String
    let help: String
    /// A toggle that is on draws in the accent color on a tinted tile.
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? AnyShapeStyle(cmuxAccentColor()) : AnyShapeStyle(hovering ? .primary : .secondary))
                .frame(width: 28, height: 28)
                .background(
                    isOn ? cmuxAccentColor().opacity(hovering ? 0.22 : 0.15) : Color.primary.opacity(hovering ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The gear menu: which CLI Chief runs on, and how it behaves.
private struct ChiefSettingsView: View {
    let memoryDirectory: URL
    let instructionsFile: URL

    @AppStorage(ChiefSettings.harnessKey) private var harness = "claude"
    @AppStorage(ChiefSettings.modelKey) private var model = ""
    @AppStorage(ChiefSettings.effortKey) private var effort = ""
    @AppStorage(ChiefSettings.autoAvoidKey) private var autoAvoid = true
    @AppStorage(ChiefSettings.globalHotkeyKey) private var globalHotkey = true
    @AppStorage(ChiefSettings.autoBriefKey) private var autoBrief = true
    @AppStorage(ChiefSettings.reportAllWorkspacesKey) private var reportAllWorkspaces = true
    @AppStorage(ChiefSettings.permissionModeKey) private var permissionModeRaw = ChiefPermissionMode.default.rawValue
    @AppStorage(ChiefSettings.projectRootsKey) private var projectRoots = ChiefSettings.defaultProjectRoots

    var body: some View {
        let selected = ChiefHarness(lenient: harness)
        Form {
            Picker(String(localized: "chief.settings.engine", defaultValue: "Runs on"), selection: $harness) {
                ForEach(ChiefHarness.allCases) { option in
                    Text(option.displayName).tag(option.rawValue)
                }
            }
            .onChange(of: harness) { _ in
                model = ""
                effort = ""
            }
            Picker(String(localized: "chief.settings.model", defaultValue: "Model"), selection: $model) {
                Text(String(format: String(localized: "chief.settings.modelDefault", defaultValue: "Default (%@)"),
                            selected.model(selected.defaultModel)?.displayName ?? selected.defaultModel)).tag("")
                ForEach(selected.models, id: \.id) { option in
                    Text(option.displayName).tag(option.id)
                }
            }
            Picker(String(localized: "chief.settings.effort", defaultValue: "Effort"), selection: $effort) {
                Text(String(localized: "chief.settings.effortDefault", defaultValue: "Default")).tag("")
                ForEach(selected.efforts(for: model.isEmpty ? selected.defaultModel : model), id: \.id) { option in
                    Text(option.displayName).tag(option.id)
                }
            }
            Toggle(String(localized: "chief.settings.autoAvoid", defaultValue: "Move out of the way of the terminal I'm working in"),
                   isOn: $autoAvoid)
            Toggle(String(localized: "chief.settings.globalHotkey", defaultValue: "⌥⇧Space shows Chief from any app"),
                   isOn: $globalHotkey)
            Toggle(String(localized: "chief.settings.autoBrief", defaultValue: "Report when agents Chief started finish or need me"),
                   isOn: $autoBrief)
            Toggle(String(localized: "chief.settings.reportAllWorkspaces", defaultValue: "Also report agents in workspaces I started myself"),
                   isOn: $reportAllWorkspaces)
            let permissionMode = ChiefPermissionMode(lenient: permissionModeRaw)
            VStack(alignment: .leading, spacing: 4) {
                Picker(String(localized: "chief.settings.permissionMode", defaultValue: "Chief's commands"),
                       selection: $permissionModeRaw) {
                    ForEach(ChiefPermissionMode.allCases) { mode in
                        Text(Self.permissionModeTitle(mode)).tag(mode.rawValue)
                    }
                }
                Text(Self.permissionModeHelp(permissionMode, harness: selected))
                    .font(.caption)
                    .foregroundStyle(permissionMode == .bypass ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "chief.settings.projectRoots", defaultValue: "Project folders"))
                TextEditor(text: $projectRoots)
                    .font(.body.monospaced())
                    .frame(height: 54)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                Text(String(localized: "chief.settings.projectRootsHelp", defaultValue: "One folder per line; each of its subfolders is a project."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(String(localized: "chief.settings.editInstructions", defaultValue: "Edit Instructions…")) {
                    NSWorkspace.shared.open(instructionsFile)
                }
                Button(String(localized: "chief.settings.openMemory", defaultValue: "Open Memory Folder")) {
                    NSWorkspace.shared.open(memoryDirectory)
                }
            }
            Text(String(
                localized: "chief.settings.note",
                defaultValue: "Chief uses your own Claude Code or Codex sign-in. Changes apply from the next message."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .padding(.vertical, 4)
    }

    /// The picker label of a permission mode.
    static func permissionModeTitle(_ mode: ChiefPermissionMode) -> String {
        switch mode {
        case .approve:
            return String(localized: "chief.settings.permissionMode.approve", defaultValue: "Ask me each time")
        case .auto:
            return String(localized: "chief.settings.permissionMode.auto", defaultValue: "Auto (classifier decides)")
        case .bypass:
            return String(localized: "chief.settings.permissionMode.bypass", defaultValue: "Never ask")
        }
    }

    /// The caption under the picker: what the mode means on this harness.
    static func permissionModeHelp(_ mode: ChiefPermissionMode, harness: ChiefHarness) -> String {
        switch (mode, harness) {
        case (.approve, _):
            return String(localized: "chief.settings.permissionModeHelp.approve",
                          defaultValue: "Read-only and fleet commands run on their own; everything else shows an approval card.")
        case (.auto, .claude):
            return String(localized: "chief.settings.permissionModeHelp.auto",
                          defaultValue: "Claude Code's auto mode: a classifier approves safe commands; anything it does not approve, and anything risky, still shows an approval card.")
        case (.auto, .codex):
            return String(localized: "chief.settings.permissionModeHelp.autoCodex",
                          defaultValue: "Codex has no classifier mode. Chief uses its nearest match: Codex asks only when a command needs to leave the sandbox, and those requests show an approval card.")
        case (.bypass, _):
            return String(localized: "chief.settings.bypassWarning",
                          defaultValue: "Chief can then run any shell command on this Mac without showing you a card first.")
        }
    }
}
