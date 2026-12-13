import CmuxTwins
import SwiftUI

/// Register an existing twin: only the registry entry is written.
struct TwinImportView: View {
    @Bindable var model: TwinImportModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "twins.common.cancel", defaultValue: "Cancel", bundle: .module))
                Text(String(localized: "twins.import.title", defaultValue: "Import Existing Twin", bundle: .module)).font(TwinStyle.title)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(String(localized: "twins.import.hint", defaultValue: "Only registers the twin in Fleet. Its config, secrets and tokens are not changed. Afterwards, create the Fleet admin token on its Secrets & Channels tab.", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let issue = model.issue { TwinMessageList(lines: [TwinIssueText.describe(issue)]) }
                    TwinSection(title: String(localized: "twins.import.section", defaultValue: "Twin", bundle: .module)) {
                        TwinWizardField(label: String(localized: "twins.wizard.id", defaultValue: "Id", bundle: .module), text: $model.twinID, placeholder: "work-twin", mono: true)
                        TwinWizardField(label: String(localized: "twins.wizard.name", defaultValue: "Name", bundle: .module), text: $model.name, placeholder: "LevelUp 工作分身")
                        HStack {
                            TwinWizardField(label: String(localized: "twins.wizard.runtime", defaultValue: "Runtime dir", bundle: .module), text: $model.runtimeDir, placeholder: "/Users/Shared/work-twin", mono: true)
                            Button(String(localized: "twins.import.readPort", defaultValue: "Read Port", bundle: .module)) { model.readPortFromConfig() }
                                .controlSize(.small)
                        }
                        HStack {
                            Text(String(localized: "twins.channel.port", defaultValue: "Port", bundle: .module)).font(TwinStyle.meta).frame(width: 90, alignment: .leading)
                            TextField("8787", value: $model.apiPort, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90)
                        }
                        TwinWizardField(label: "launchd label", text: $model.launchdLabel, placeholder: "land.levelup.work-twin", mono: true)
                        TwinWizardField(label: String(localized: "twins.wizard.code", defaultValue: "work-twin code", bundle: .module), text: $model.codeDir, placeholder: TwinRegistryEntry.defaultCodeDir, mono: true)
                        TwinWizardField(label: "node", text: $model.nodeBin, placeholder: "/opt/homebrew/bin/node", mono: true)
                    }
                    TwinMessageList(lines: model.problems.map(TwinIssueText.describe))
                    if model.isImported {
                        TwinStatusBadge(color: TwinStyle.ok, text: String(localized: "twins.import.done", defaultValue: "Imported. Open it and create the admin token under Secrets & Channels.", bundle: .module))
                        Button(String(localized: "twins.wizard.finish", defaultValue: "Done", bundle: .module), action: close)
                    } else {
                        HStack {
                            Button(String(localized: "twins.import.check", defaultValue: "Check", bundle: .module)) { model.check() }
                            Button(String(localized: "twins.import.register", defaultValue: "Import", bundle: .module)) { model.importTwin() }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
