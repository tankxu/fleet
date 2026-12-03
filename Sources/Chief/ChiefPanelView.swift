import AppKit
import CmuxChief
import SwiftUI

/// The Chief window's content: header, chat and text box.
struct ChiefPanelView: View {
    @ObservedObject var service: ChiefService
    let controller: ChiefPanelController

    @State private var text = ""
    @State private var composerHeight = ChiefComposer.minHeight
    @State private var showsSettings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .background(.regularMaterial)
        // The panel's title bar is hidden; the header sits where it would be.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: ChiefPanelController.minimumSize.width, minHeight: ChiefPanelController.minimumSize.height)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
            Text(String(localized: "chief.title", defaultValue: "Chief"))
                .font(.headline)
            Text(service.isRunning
                 ? String(localized: "chief.status.working", defaultValue: "Working…")
                 : service.harnessDisplayName)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                service.newConversation()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chief.button.newChat", defaultValue: "New Chat"))
            Button {
                showsSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chief.button.settings", defaultValue: "Chief Settings"))
            .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                ChiefSettingsView(memoryDirectory: service.memory.paths.directory,
                                  instructionsFile: service.memory.paths.instructions)
            }
            Button {
                controller.hide()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chief.button.hide", defaultValue: "Hide (Esc)"))
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: Transcript

    private var transcript: some View {
        let actions = ChiefRowActions(
            answer: { [weak service] id, choice in service?.answer(id, choice: choice) },
            show: { [weak controller] workspaceID in controller?.showWorkspace(workspaceID) },
            forget: { [weak service] id in service?.forgetFact(entryID: id) }
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if service.entries.isEmpty, service.draft.isEmpty {
                        ChiefEmptyState()
                    }
                    ForEach(service.entries) { entry in
                        ChiefRow(entry: entry, actions: actions)
                            .id(entry.id)
                    }
                    if service.isRunning {
                        ChiefDraftRow(text: service.draft)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(12)
            }
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .onChange(of: service.entries.count) { _ in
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
        HStack(alignment: .bottom, spacing: 8) {
            ChiefComposer(
                text: $text,
                height: $composerHeight,
                placeholder: String(localized: "chief.composer.placeholder", defaultValue: "Ask Chief to start, resume or check on agents…"),
                focusRequests: controller.focusRequests.eraseToAnyPublisher(),
                onSubmit: submit,
                onEscape: { [weak controller] in controller?.hide() }
            )
            .frame(height: composerHeight)
            if service.isRunning, text.isEmpty {
                Button {
                    service.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "chief.button.stop", defaultValue: "Stop"))
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(String(localized: "chief.button.send", defaultValue: "Send"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func submit() {
        let message = text
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = ""
        composerHeight = ChiefComposer.minHeight
        service.send(message)
    }
}

/// What rows can ask the service to do. Rows get closures, never the store.
struct ChiefRowActions {
    var answer: (UUID, String) -> Void
    var show: (String) -> Void
    var forget: (UUID) -> Void
}

private struct ChiefEmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "chief.empty.title", defaultValue: "Tell Chief what you want done."))
                .font(.headline)
            Text(String(
                localized: "chief.empty.body",
                defaultValue: "Chief starts coding agents in their own workspaces, resumes old sessions and tells you when agents finish or need you. Try:"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            ForEach(ChiefEmptyState.examples, id: \.self) { example in
                Text("“\(example)”")
                    .font(.callout)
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
    let actions: ChiefRowActions

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(entry.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
            }
        case .chief:
            ChiefMessageText(text: entry.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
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
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.text)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        case .memory:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "brain")
                    .foregroundStyle(.secondary)
                Text(String(format: String(localized: "chief.memory.saved", defaultValue: "Chief will remember: %@"), entry.text))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .strikethrough(entry.status == "forgotten")
                Spacer(minLength: 4)
                if entry.status != "forgotten" {
                    Button(String(localized: "chief.memory.undo", defaultValue: "Undo")) { actions.forget(entry.id) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        case .error:
            Label(entry.text, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}

/// Chief's reply with inline Markdown (code spans, bold, links).
private struct ChiefMessageText: View {
    let text: String

    var body: some View {
        Text(Self.attributed(text))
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
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ChiefMessageText(text: text)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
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
            .frame(width: 14)
            Text(entry.text)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

private struct ChiefApprovalRow: View {
    let entry: ChiefEntry
    let answer: (UUID, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "chief.approval.title", defaultValue: "Chief wants to run"), systemImage: "hand.raised")
                .font(.caption.weight(.semibold))
            Text(entry.text)
                .font(.caption.monospaced())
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
                .controlSize(.small)
            } else {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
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

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.status == "needs-input" ? "questionmark.bubble.fill" : "checkmark.circle.fill")
                .foregroundStyle(entry.status == "needs-input" ? Color.orange : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.caption.weight(.semibold))
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 4)
            if let workspaceID = entry.workspaceID {
                Button(String(localized: "chief.event.show", defaultValue: "Show")) { show(workspaceID) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private var headline: String {
        let title = entry.detail ?? ""
        if entry.status == "needs-input" {
            return String(format: String(localized: "chief.event.needsInput", defaultValue: "%@ needs you"), title)
        }
        return String(format: String(localized: "chief.event.finished", defaultValue: "%@ finished"), title)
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
    @AppStorage(ChiefSettings.bypassPermissionsKey) private var bypass = false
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
            Toggle(String(localized: "chief.settings.bypass", defaultValue: "Run all of Chief's commands without asking"),
                   isOn: $bypass)
            if bypass {
                Text(String(
                    localized: "chief.settings.bypassWarning",
                    defaultValue: "Chief can then run any shell command on this Mac without showing you a card first."
                ))
                .font(.caption)
                .foregroundStyle(.orange)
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
}
