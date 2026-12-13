import CmuxTwins
import SwiftUI

/// Secrets & channels: API tokens (name + identity; issue once, revoke), the
/// Fleet admin token, and each channel secret (set/replace/revoke; never shown).
struct TwinSecretsTab: View {
    @Bindable var model: TwinDetailModel
    @State private var newTokenName = ""
    @State private var editingSecret: TwinSecretField?
    @State private var revokingSecret: TwinSecretField?
    @State private var revokingToken: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TwinSection(title: String(localized: "twins.secrets.admin", defaultValue: "Fleet admin token", bundle: .module)) {
                TwinStatusBadge(color: model.ownerTokenInKeychain ? TwinStyle.ok : TwinStyle.warn,
                                text: model.ownerTokenInKeychain
                                    ? String(localized: "twins.secrets.adminStored", defaultValue: "In keychain (api:fleet-admin)", bundle: .module)
                                    : String(localized: "twins.secrets.adminMissing", defaultValue: "Not set: Fleet cannot read this gatekeeper", bundle: .module))
                TwinKeyValue(key: String(localized: "twins.secrets.keychain", defaultValue: "Keychain", bundle: .module), value: model.keychainService + " / fleet-admin", mono: true)
                Button(model.ownerTokenInKeychain
                       ? String(localized: "twins.secrets.adminRotate", defaultValue: "Rotate Admin Token", bundle: .module)
                       : String(localized: "twins.secrets.adminCreate", defaultValue: "Create Admin Token", bundle: .module)) { model.setUpOwnerToken() }
                    .controlSize(.small)
                    .disabled(model.isBusy || model.draft?.apiTokenFile.isEmpty != false)
                Text(String(localized: "twins.secrets.adminHint", defaultValue: "Goes straight into the keychain and is never displayed.", bundle: .module))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
            }
            TwinSection(title: String(localized: "twins.secrets.tokens", defaultValue: "API tokens", bundle: .module)) {
                if model.tokens.isEmpty {
                    Text(String(localized: "twins.secrets.noTokens", defaultValue: "No tokens.", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
                }
                ForEach(model.tokens) { token in
                    HStack {
                        Text(token.name).font(TwinStyle.mono.weight(.semibold))
                        Text(token.identity).font(TwinStyle.mono).foregroundStyle(.secondary)
                        Spacer()
                        Button(String(localized: "twins.secrets.revoke", defaultValue: "Revoke", bundle: .module), role: .destructive) { revokingToken = token.name }
                            .controlSize(.small)
                    }
                }
                HStack {
                    TextField(String(localized: "twins.secrets.tokenName", defaultValue: "name (a-z 0-9 _ -)", bundle: .module), text: $newTokenName)
                        .textFieldStyle(.roundedBorder).font(TwinStyle.mono)
                    Button(String(localized: "twins.secrets.issue", defaultValue: "Generate", bundle: .module)) {
                        model.issueToken(name: newTokenName)
                        newTokenName = ""
                    }
                    .controlSize(.small)
                    .disabled(newTokenName.range(of: #"^[a-z0-9_-]{1,32}$"#, options: .regularExpression) == nil || model.isBusy)
                }
                Text(String(localized: "twins.secrets.tokenHint", defaultValue: "The plaintext is shown once. Add api:<name> to a person on the Config tab.", bundle: .module))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
            }
            TwinSection(title: String(localized: "twins.secrets.channels", defaultValue: "Channel secrets", bundle: .module)) {
                ForEach(TwinSecretField.allCases) { field in
                    TwinSecretRow(field: field, status: model.secretStatus[field], disabled: model.isBusy,
                                  set: { editingSecret = field }, revoke: { revokingSecret = field })
                }
                Text(String(localized: "twins.secrets.pathHint", defaultValue: "Paths come from the saved config; change them on the Config tab first.", bundle: .module))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editingSecret) { field in
            TwinSecretEntrySheet(title: TwinIssueText.secretName(field), path: model.secretStatus[field]?.path ?? "") { secret in
                model.setSecret(field, value: secret)
            }
        }
        .sheet(isPresented: Binding(get: { model.issuedToken != nil }, set: { if !$0 { model.dismissIssuedToken() } })) {
            if let issued = model.issuedToken {
                TwinIssuedTokenSheet(name: issued.name, identity: issued.identity, token: issued.token) { model.dismissIssuedToken() }
            }
        }
        .confirmationDialog(String(localized: "twins.secrets.revokeSecretTitle", defaultValue: "Revoke this secret?", bundle: .module),
                            isPresented: Binding(get: { revokingSecret != nil }, set: { if !$0 { revokingSecret = nil } }),
                            presenting: revokingSecret) { field in
            Button(String(localized: "twins.secrets.revoke", defaultValue: "Revoke", bundle: .module), role: .destructive) { model.revokeSecret(field) }
        } message: { field in
            Text(String(format: String(localized: "twins.secrets.revokeSecretBody", defaultValue: "Deletes the %@ file and turns off its channel in config.json.", bundle: .module), TwinIssueText.secretName(field)))
        }
        .confirmationDialog(String(localized: "twins.secrets.revokeTokenTitle", defaultValue: "Revoke this token?", bundle: .module),
                            isPresented: Binding(get: { revokingToken != nil }, set: { if !$0 { revokingToken = nil } }),
                            presenting: revokingToken) { name in
            Button(String(localized: "twins.secrets.revoke", defaultValue: "Revoke", bundle: .module), role: .destructive) { model.revokeToken(name) }
        } message: { name in
            Text(String(format: String(localized: "twins.secrets.revokeTokenBody", defaultValue: "Clients using “%@” stop working immediately.", bundle: .module), name))
        }
    }
}

struct TwinSecretRow: View {
    let field: TwinSecretField
    let status: TwinSecretFileStatus?
    let disabled: Bool
    let set: () -> Void
    let revoke: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(TwinIssueText.secretName(field)).font(TwinStyle.body)
                Spacer()
                Button(status?.isSet == true
                       ? String(localized: "twins.secrets.replace", defaultValue: "Replace…", bundle: .module)
                       : String(localized: "twins.secrets.set", defaultValue: "Set…", bundle: .module), action: set)
                    .disabled(disabled || (status?.path ?? "").isEmpty)
                Button(String(localized: "twins.secrets.revoke", defaultValue: "Revoke", bundle: .module), role: .destructive, action: revoke)
                    .disabled(disabled || status?.isSet != true)
            }
            .controlSize(.small)
            HStack(spacing: 10) {
                if let status, status.isSet {
                    TwinStatusBadge(color: TwinStyle.ok, text: String(localized: "twins.secrets.isSet", defaultValue: "Set", bundle: .module))
                    TwinStatusBadge(color: status.modeOK ? TwinStyle.ok : TwinStyle.bad,
                                    text: status.modeOK
                                        ? String(localized: "twins.secrets.modeOK", defaultValue: "Permissions OK", bundle: .module)
                                        : String(localized: "twins.secrets.modeBad", defaultValue: "Permissions wrong (not 600)", bundle: .module))
                    Text(TwinDateText.string(status.modified)).font(TwinStyle.meta).foregroundStyle(.secondary)
                } else {
                    TwinStatusBadge(color: TwinStyle.idle, text: String(localized: "twins.secrets.notSet", defaultValue: "Not set", bundle: .module))
                }
            }
            Text(status?.path.nilIfEmpty ?? String(localized: "twins.secrets.noPath", defaultValue: "no path in config", bundle: .module))
                .font(TwinStyle.mono).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }
}

