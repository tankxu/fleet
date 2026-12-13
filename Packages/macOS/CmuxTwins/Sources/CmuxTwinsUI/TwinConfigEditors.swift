import CmuxTwins
import SwiftUI

/// People, identities and owner (config tab and wizard step 2).
struct TwinPeopleEditor: View {
    @Binding var draft: TwinConfigDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($draft.people) { $person in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField(String(localized: "twins.people.key", defaultValue: "key", bundle: .module), text: $person.key)
                            .textFieldStyle(.roundedBorder).font(TwinStyle.mono).frame(width: 90)
                        TextField(String(localized: "twins.people.name", defaultValue: "Name", bundle: .module), text: $person.name)
                            .textFieldStyle(.roundedBorder)
                        Button { draft.people.removeAll { $0.id == person.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help(String(localized: "twins.common.remove", defaultValue: "Remove", bundle: .module))
                    }
                    TwinStringListEditor(items: $person.ids, placeholder: "levelup:0x… / api:name / telegram:123")
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.08)))
            }
            Button { draft.people.append(TwinPersonDraft(key: "", name: "", ids: [])) } label: {
                Label(String(localized: "twins.people.add", defaultValue: "Add person", bundle: .module), systemImage: "person.badge.plus").font(TwinStyle.meta)
            }
            .buttonStyle(.borderless)
            Picker(String(localized: "twins.people.owner", defaultValue: "Owner", bundle: .module), selection: $draft.owner) {
                ForEach(draft.people.map(\.key).filter { !$0.isEmpty }, id: \.self) { Text($0).tag($0) }
                if !draft.people.contains(where: { $0.key == draft.owner }) { Text(draft.owner.isEmpty ? "—" : draft.owner).tag(draft.owner) }
            }
            .font(TwinStyle.meta)
            Text(String(localized: "twins.people.ownerHint", defaultValue: "The owner's ids must include api:fleet-admin for Fleet to read the gatekeeper.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary)
        }
    }
}

/// Group whitelist and per-command allow lists (config tab and wizard step 3).
struct TwinPermissionsEditor: View {
    @Binding var draft: TwinConfigDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "twins.perm.groups", defaultValue: "Group whitelist (with channel prefix)", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
            TwinStringListEditor(items: $draft.groups, placeholder: "levelup:123 / telegram:-100…")
            Divider()
            ForEach(TwinConfigDraft.commandNames, id: \.self) { command in
                TwinCommandRuleEditor(command: command, people: draft.people.map(\.key).filter { !$0.isEmpty },
                                      rule: Binding(get: { draft.commands[command] ?? .people([]) }, set: { draft.commands[command] = $0 }))
            }
        }
    }
}

/// One command's rule: everyone, initiator, or chosen people.
struct TwinCommandRuleEditor: View {
    let command: String
    let people: [String]
    @Binding var rule: TwinCommandRule

    private enum Mode: Hashable { case everyone, initiator, people }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(command).font(TwinStyle.mono).frame(width: 80, alignment: .leading)
                Picker("", selection: Binding<Mode>(
                    get: {
                        switch rule {
                        case .everyone: return .everyone
                        case .initiator: return .initiator
                        case .people: return .people
                        }
                    },
                    set: { mode in
                        switch mode {
                        case .everyone: rule = .everyone
                        case .initiator: rule = .initiator
                        case .people: if case .people = rule {} else { rule = .people([]) }
                        }
                    })) {
                    Text(String(localized: "twins.perm.everyone", defaultValue: "Everyone (*)", bundle: .module)).tag(Mode.everyone)
                    Text(String(localized: "twins.perm.initiator", defaultValue: "Initiator", bundle: .module)).tag(Mode.initiator)
                    Text(String(localized: "twins.perm.people", defaultValue: "These people", bundle: .module)).tag(Mode.people)
                }
                .labelsHidden()
                .controlSize(.small)
            }
            if case .people(let list) = rule {
                HStack(spacing: 8) {
                    ForEach(people, id: \.self) { person in
                        Toggle(person, isOn: Binding(
                            get: { list.contains(person) },
                            set: { on in rule = .people(on ? list + [person] : list.filter { $0 != person }) }
                        ))
                        .toggleStyle(.checkbox).font(TwinStyle.meta)
                    }
                }
                .padding(.leading, 84)
            }
        }
    }
}

/// GitHub and research repositories (config tab and wizard step 4).
struct TwinRepositoriesEditor: View {
    @Binding var draft: TwinConfigDraft
    var showSecretPaths = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(String(localized: "twins.repo.githubEnabled", defaultValue: "GitHub reviews", bundle: .module), isOn: $draft.githubEnabled)
            if draft.githubEnabled {
                Text(String(localized: "twins.repo.githubRepos", defaultValue: "Repository whitelist (owner/name)", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
                TwinStringListEditor(items: $draft.githubRepos, placeholder: "owner/repo")
                if showSecretPaths {
                    TwinSecretPathField(field: .githubReadToken, draft: $draft)
                    TwinSecretPathField(field: .githubCommentToken, draft: $draft)
                }
            }
            Divider()
            Text(String(localized: "twins.repo.research", defaultValue: "Research repositories", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
            ForEach($draft.researchRepos) { $repo in
                HStack(spacing: 4) {
                    TextField(String(localized: "twins.repo.name", defaultValue: "name", bundle: .module), text: $repo.name)
                        .textFieldStyle(.roundedBorder).font(TwinStyle.mono).frame(width: 110)
                    TextField(String(localized: "twins.repo.path", defaultValue: "/absolute/path", bundle: .module), text: $repo.path)
                        .textFieldStyle(.roundedBorder).font(TwinStyle.mono)
                    Button { draft.researchRepos.removeAll { $0.id == repo.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            Button { draft.researchRepos.append(TwinResearchRepoDraft(name: "", path: "")) } label: {
                Label(String(localized: "twins.common.add", defaultValue: "Add", bundle: .module), systemImage: "plus.circle").font(TwinStyle.meta)
            }
            .buttonStyle(.borderless)
            HStack {
                Text(String(localized: "twins.repo.ref", defaultValue: "Branch / ref", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
                TextField("main", text: $draft.researchRef).textFieldStyle(.roundedBorder).font(TwinStyle.mono).frame(width: 140)
            }
        }
    }
}

/// A secret file path (never the secret).
struct TwinSecretPathField: View {
    let field: TwinSecretField
    @Binding var draft: TwinConfigDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(TwinIssueText.secretName(field) + " — " + String(localized: "twins.secret.pathLabel", defaultValue: "file path", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary)
            TextField("/Users/…", text: Binding(get: { draft.secretPaths[field] ?? "" }, set: { draft.secretPaths[field] = $0 }))
                .textFieldStyle(.roundedBorder).font(TwinStyle.mono)
        }
    }
}

/// Channel switches, ports, modes and full-text flags (config tab and wizard step 5).
struct TwinChannelsEditor: View {
    @Binding var draft: TwinConfigDraft
    var showSecretPaths = true
    var showAPIPort = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("LevelUp", isOn: $draft.levelupEnabled)
            if draft.levelupEnabled {
                Toggle(String(localized: "twins.channel.fullText", defaultValue: "Send full text", bundle: .module), isOn: $draft.levelupFullText).padding(.leading, 16)
                if showSecretPaths { TwinSecretPathField(field: .levelupToken, draft: $draft).padding(.leading, 16) }
            }
            Divider()
            Toggle("API (127.0.0.1)", isOn: $draft.apiEnabled)
            if draft.apiEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    if showAPIPort {
                        HStack {
                            Text(String(localized: "twins.channel.port", defaultValue: "Port", bundle: .module)).font(TwinStyle.meta)
                            TextField("8787", value: $draft.apiPort, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 80)
                        }
                    }
                    Toggle(String(localized: "twins.channel.fullText", defaultValue: "Send full text", bundle: .module), isOn: $draft.apiFullText)
                    if showSecretPaths {
                        Text(String(localized: "twins.channel.tokenFile", defaultValue: "API token file (hashes only)", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
                        TextField("/Users/…/api-tokens.json", text: $draft.apiTokenFile).textFieldStyle(.roundedBorder).font(TwinStyle.mono)
                    }
                }
                .padding(.leading, 16)
            }
            Divider()
            Toggle("Telegram", isOn: $draft.telegramEnabled)
            if draft.telegramEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Picker(String(localized: "twins.channel.mode", defaultValue: "Mode", bundle: .module), selection: $draft.telegramMode) {
                        Text(String(localized: "twins.channel.polling", defaultValue: "Long polling", bundle: .module)).tag("polling")
                        Text("Webhook").tag("webhook")
                    }
                    .pickerStyle(.segmented)
                    if draft.telegramMode == "webhook" {
                        HStack {
                            Text(String(localized: "twins.channel.webhookPort", defaultValue: "Webhook port", bundle: .module)).font(TwinStyle.meta)
                            TextField("8788", value: $draft.telegramWebhookPort, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 80)
                        }
                    }
                    Toggle(String(localized: "twins.channel.fullText", defaultValue: "Send full text", bundle: .module), isOn: $draft.telegramFullText)
                    if showSecretPaths {
                        TwinSecretPathField(field: .telegramToken, draft: $draft)
                        if draft.telegramMode == "webhook" { TwinSecretPathField(field: .telegramWebhookSecret, draft: $draft) }
                    }
                }
                .padding(.leading, 16)
            }
            Divider()
            Toggle(String(localized: "twins.channel.vault", defaultValue: "Vault (SSH)", bundle: .module), isOn: $draft.vaultEnabled)
            if draft.vaultEnabled, showSecretPaths {
                TwinSecretPathField(field: .vaultSSHKey, draft: $draft).padding(.leading, 16)
            }
        }
        .font(TwinStyle.body)
    }
}

/// Session mode, setting sources and slot count.
struct TwinSessionsEditor: View {
    @Binding var draft: TwinConfigDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(String(localized: "twins.sessions.mode", defaultValue: "Session mode", bundle: .module), selection: $draft.sessionsMode) {
                Text("headless").tag("headless")
                Text("fleet").tag("fleet")
            }
            .pickerStyle(.segmented)
            HStack {
                Text("settingSources").font(TwinStyle.mono)
                TextField("project,local", text: $draft.settingSources).textFieldStyle(.roundedBorder).font(TwinStyle.mono)
            }
            Stepper(value: $draft.maxConcurrentSessions, in: 1...9) {
                Text(String(format: String(localized: "twins.sessions.slots", defaultValue: "Slots per profile: %@", bundle: .module), String(draft.maxConcurrentSessions)))
                    .font(TwinStyle.meta)
            }
            Text(String(localized: "twins.sessions.slotsHint", defaultValue: "After changing the slot count, rerun install-profiles.sh and trust the new slots.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary)
        }
    }
}
