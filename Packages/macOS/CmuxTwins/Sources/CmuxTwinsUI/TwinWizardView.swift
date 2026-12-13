import CmuxTwins
import SwiftUI

/// The new-twin wizard: six steps, then trust and launchd.
struct TwinWizardView: View {
    @Bindable var model: TwinWizardModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "twins.common.cancel", defaultValue: "Cancel", bundle: .module))
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "twins.wizard.title", defaultValue: "New Twin", bundle: .module)).font(TwinStyle.title)
                    Text(String(format: String(localized: "twins.wizard.step", defaultValue: "Step %@ of 6 · %@", bundle: .module),
                                String(model.step.rawValue), Self.title(model.step)))
                        .font(TwinStyle.meta).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ProgressView(value: Double(model.step.rawValue), total: 6).padding(.horizontal, 14)
            Divider().padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let issue = model.issue { TwinMessageList(lines: [TwinIssueText.describe(issue)]) }
                    switch model.step {
                    case .identity: TwinWizardIdentityStep(model: model)
                    case .people: TwinSection(title: Self.title(.people)) { TwinPeopleEditor(draft: $model.draft) }
                    case .permissions: TwinSection(title: Self.title(.permissions)) { TwinPermissionsEditor(draft: $model.draft) }
                    case .repositories: TwinSection(title: Self.title(.repositories)) { TwinRepositoriesEditor(draft: $model.draft, showSecretPaths: false) }
                    case .channels: TwinWizardChannelsStep(model: model)
                    case .confirm: TwinWizardConfirmStep(model: model, close: close)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(String(localized: "twins.wizard.back", defaultValue: "Back", bundle: .module)) { model.back() }
                    .disabled(model.step == .identity || model.phase == .created || isCreating)
                Spacer()
                if model.isChecking { ProgressView().controlSize(.small) }
                if model.step != .confirm {
                    Button(String(localized: "twins.wizard.next", defaultValue: "Next", bundle: .module)) { model.next() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isChecking)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var isCreating: Bool {
        if case .creating = model.phase { return true }
        return false
    }

    static func title(_ step: TwinWizardModel.Step) -> String {
        switch step {
        case .identity: return String(localized: "twins.wizard.s1", defaultValue: "Name & runtime directory", bundle: .module)
        case .people: return String(localized: "twins.wizard.s2", defaultValue: "People & owner", bundle: .module)
        case .permissions: return String(localized: "twins.wizard.s3", defaultValue: "Groups & command permissions", bundle: .module)
        case .repositories: return String(localized: "twins.wizard.s4", defaultValue: "GitHub & research", bundle: .module)
        case .channels: return String(localized: "twins.wizard.s5", defaultValue: "Channels & secrets", bundle: .module)
        case .confirm: return String(localized: "twins.wizard.s6", defaultValue: "Confirm & create", bundle: .module)
        }
    }
}

/// Step 1.
struct TwinWizardIdentityStep: View {
    @Bindable var model: TwinWizardModel

    var body: some View {
        TwinSection(title: TwinWizardView.title(.identity)) {
            TwinWizardField(label: String(localized: "twins.wizard.id", defaultValue: "Id", bundle: .module), text: $model.twinID, placeholder: "demo", mono: true)
            TwinWizardField(label: String(localized: "twins.wizard.name", defaultValue: "Name", bundle: .module), text: $model.name, placeholder: "LevelUp 工作分身")
            TwinWizardField(label: String(localized: "twins.wizard.runtime", defaultValue: "Runtime dir", bundle: .module), text: $model.runtimeDir, placeholder: "/Users/Shared/work-twin-<id>", mono: true)
            HStack {
                Text(String(localized: "twins.channel.port", defaultValue: "Port", bundle: .module)).font(TwinStyle.meta).frame(width: 90, alignment: .leading)
                TextField("8787", value: $model.apiPort, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90)
            }
            TwinWizardField(label: "launchd label", text: $model.launchdLabel, placeholder: "land.levelup.work-twin-<id>", mono: true)
            TwinWizardField(label: String(localized: "twins.wizard.code", defaultValue: "work-twin code", bundle: .module), text: $model.codeDir, placeholder: "/Users/Shared/LocalDev/warmup/work-twin", mono: true)
            TwinWizardField(label: "node", text: $model.nodeBin, placeholder: "/opt/homebrew/bin/node", mono: true)
            TwinMessageList(lines: model.conflicts.map(TwinIssueText.describe))
        }
    }
}

struct TwinWizardField: View {
    let label: String
    @Binding var text: String
    let placeholder: String
    var mono = false

    var body: some View {
        HStack {
            Text(label).font(TwinStyle.meta).frame(width: 90, alignment: .leading)
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).font(mono ? TwinStyle.mono : TwinStyle.body)
        }
    }
}

/// Step 5: channel switches, then a secure field per needed secret.
struct TwinWizardChannelsStep: View {
    @Bindable var model: TwinWizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TwinMessageList(lines: model.conflicts.map(TwinIssueText.describe))
            TwinSection(title: TwinWizardView.title(.channels)) {
                TwinChannelsEditor(draft: $model.draft, showSecretPaths: false, showAPIPort: false)
            }
            TwinSection(title: String(localized: "twins.secrets.channels", defaultValue: "Channel secrets", bundle: .module)) {
                if neededSecrets.isEmpty {
                    Text(String(localized: "twins.wizard.noSecrets", defaultValue: "No secrets needed for these channels.", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
                }
                ForEach(neededSecrets) { field in
                    TwinWizardSecretField(field: field, path: model.draft.secretPaths[field] ?? "",
                                          isStaged: model.pendingSecrets.contains(field)) { secret in model.stageSecret(field, value: secret) }
                }
                Text(String(format: String(localized: "twins.wizard.secretDir", defaultValue: "Secret files go in %@ (mode 700). They are written when you create the twin.", bundle: .module), model.secretDirectory))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
            }
        }
    }

    private var neededSecrets: [TwinSecretField] {
        var fields: [TwinSecretField] = []
        if model.draft.levelupEnabled { fields.append(.levelupToken) }
        if model.draft.telegramEnabled { fields.append(.telegramToken) }
        if model.draft.telegramEnabled, model.draft.telegramMode == "webhook" { fields.append(.telegramWebhookSecret) }
        if model.draft.githubEnabled { fields += [.githubReadToken, .githubCommentToken] }
        if model.draft.vaultEnabled { fields.append(.vaultSSHKey) }
        return fields
    }
}

/// One staged secret in the wizard: secure field; the value leaves the view on "Keep".
struct TwinWizardSecretField: View {
    let field: TwinSecretField
    let path: String
    let isStaged: Bool
    let stage: (TwinSecret) -> Void
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(TwinIssueText.secretName(field)).font(TwinStyle.body)
                Spacer()
                if isStaged { TwinStatusBadge(color: TwinStyle.ok, text: String(localized: "twins.wizard.staged", defaultValue: "Ready to write", bundle: .module)) }
            }
            HStack {
                SecureField(String(localized: "twins.secretEntry.placeholder", defaultValue: "Paste the secret", bundle: .module), text: $value)
                    .textFieldStyle(.roundedBorder)
                    .privacySensitive()
                Button(String(localized: "twins.wizard.keep", defaultValue: "Keep", bundle: .module)) {
                    let secret = TwinSecret(value)
                    value = ""
                    stage(secret)
                }
                .controlSize(.small)
                .disabled(value.isEmpty)
            }
            Text(path).font(TwinStyle.mono).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
        .onDisappear { value = "" }
    }
}

/// Step 6: summary, create, then trust and launchd.
struct TwinWizardConfirmStep: View {
    @Bindable var model: TwinWizardModel
    let close: () -> Void

    static func phaseText(_ phase: String) -> String {
        switch phase {
        case "check": return String(localized: "twins.wizard.phase.check", defaultValue: "Checking conflicts…", bundle: .module)
        case "directories": return String(localized: "twins.wizard.phase.dirs", defaultValue: "Creating directories…", bundle: .module)
        case "ownerToken": return String(localized: "twins.wizard.phase.token", defaultValue: "Creating admin token…", bundle: .module)
        case "config": return String(localized: "twins.wizard.phase.config", defaultValue: "Writing secrets and config (check-config)…", bundle: .module)
        case "profiles": return String(localized: "twins.wizard.phase.profiles", defaultValue: "Running install-profiles.sh…", bundle: .module)
        case "registry": return String(localized: "twins.wizard.phase.registry", defaultValue: "Registering…", bundle: .module)
        default: return phase
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TwinSection(title: TwinWizardView.title(.confirm)) {
                TwinKeyValue(key: String(localized: "twins.wizard.id", defaultValue: "Id", bundle: .module), value: model.twinID, mono: true)
                TwinKeyValue(key: String(localized: "twins.wizard.name", defaultValue: "Name", bundle: .module), value: model.name)
                TwinKeyValue(key: String(localized: "twins.wizard.runtime", defaultValue: "Runtime dir", bundle: .module), value: model.runtimeDir, mono: true)
                TwinKeyValue(key: "API", value: model.draft.apiEnabled ? "127.0.0.1:\(model.apiPort)" : "—", mono: true)
                TwinKeyValue(key: "launchd", value: model.launchdLabel, mono: true)
                TwinKeyValue(key: String(localized: "twins.wizard.channels", defaultValue: "Channels", bundle: .module), value: model.enabledChannels.map(TwinIssueText.channelName).joined(separator: ", "))
                TwinKeyValue(key: String(localized: "twins.people.owner", defaultValue: "Owner", bundle: .module), value: model.draft.owner, mono: true)
                TwinKeyValue(key: String(localized: "twins.wizard.secretsStaged", defaultValue: "Secrets to write", bundle: .module), value: String(model.pendingSecrets.count))
                Text(String(localized: "twins.wizard.plan", defaultValue: "Create runs: admin token → keychain; config.json (check-config first, then atomic write, mode 600); install-profiles.sh; registry.", bundle: .module))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
                if case .creating(let phase) = model.phase {
                    HStack { ProgressView().controlSize(.small); Text(Self.phaseText(phase)).font(TwinStyle.meta) }
                }
                TwinMessageList(lines: model.conflicts.map(TwinIssueText.describe))
                TwinMessageList(lines: model.checkErrors)
                TwinMessageList(lines: model.checkWarnings, color: TwinStyle.warn)
                if model.phase == .editing || model.phase == .failed {
                    Button(String(localized: "twins.wizard.create", defaultValue: "Create Twin", bundle: .module)) { model.create() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            if model.phase == .created {
                TwinSection(title: String(localized: "twins.wizard.trust", defaultValue: "Trust the slots", bundle: .module)) {
                    Text(String(localized: "twins.wizard.trustHint", defaultValue: "Each slot must be trusted by Claude Code once: open a terminal in it, run claude, check that the prompt only allows Edit(/outbox/**) and Read(/**), choose “Yes, I trust this folder”, then exit.", bundle: .module))
                        .font(TwinStyle.meta).fixedSize(horizontal: false, vertical: true)
                    ForEach(model.slotDirectories, id: \.self) { dir in
                        HStack {
                            Text(dir).font(TwinStyle.mono).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button(String(localized: "twins.wizard.openTerminal", defaultValue: "Open Terminal", bundle: .module)) { model.openTrustTerminal(dir) }
                                .controlSize(.small)
                        }
                    }
                }
                TwinSection(title: "launchd") {
                    if let state = model.launchdState {
                        TwinStatusBadge(color: state.running ? TwinStyle.ok : state.loaded ? .blue : TwinStyle.warn,
                                        text: state.running
                                            ? String(localized: "twins.notice.started", defaultValue: "Gatekeeper is running.", bundle: .module)
                                            : state.loaded
                                                ? String(localized: "twins.list.launchdLoaded", defaultValue: "launchd loaded", bundle: .module) + (state.state.map { " (\($0))" } ?? "")
                                                : String(localized: "twins.notice.notRunning", defaultValue: "Gatekeeper is not running.", bundle: .module))
                    } else {
                        Button(String(localized: "twins.wizard.installStart", defaultValue: "Install launchd Job & Start", bundle: .module)) { model.installLaunchdAndStart() }
                            .controlSize(.small)
                    }
                    if let diff = model.pendingPlistDiff {
                        TwinPlistDiffView(diff: diff, confirm: { model.installLaunchdAndStart(replace: true) }, cancel: { model.cancelPlistReplace() })
                    }
                }
                if !model.installLog.isEmpty {
                    TwinSection(title: "install-profiles.sh") {
                        Text(model.installLog).font(TwinStyle.mono).textSelection(.enabled).lineLimit(14)
                    }
                }
                Button(String(localized: "twins.wizard.finish", defaultValue: "Done", bundle: .module), action: close)
            }
        }
    }
}
