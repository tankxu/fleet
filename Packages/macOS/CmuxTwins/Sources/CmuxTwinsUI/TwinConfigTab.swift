import CmuxTwins
import SwiftUI

/// Config: grouped editors; save runs check-config first and shows its errors in place.
struct TwinConfigTab: View {
    @Bindable var model: TwinDetailModel

    var body: some View {
        if let binding = Binding($model.draft) {
            VStack(alignment: .leading, spacing: 14) {
                TwinMessageList(lines: model.configErrors)
                TwinMessageList(lines: model.configWarnings, color: TwinStyle.warn)
                TwinSection(title: String(localized: "twins.config.people", defaultValue: "People & owner", bundle: .module)) { TwinPeopleEditor(draft: binding) }
                TwinSection(title: String(localized: "twins.config.permissions", defaultValue: "Groups & commands", bundle: .module)) { TwinPermissionsEditor(draft: binding) }
                TwinSection(title: String(localized: "twins.config.repos", defaultValue: "GitHub & research", bundle: .module)) { TwinRepositoriesEditor(draft: binding) }
                TwinSection(title: String(localized: "twins.config.channels", defaultValue: "Channels", bundle: .module)) { TwinChannelsEditor(draft: binding) }
                TwinSection(title: String(localized: "twins.config.sessions", defaultValue: "Sessions", bundle: .module)) { TwinSessionsEditor(draft: binding) }
                HStack {
                    Button(String(localized: "twins.config.save", defaultValue: "Check & Save", bundle: .module)) { model.saveConfig() }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!model.configIsDirty || model.isBusy)
                    Button(String(localized: "twins.config.revert", defaultValue: "Revert", bundle: .module)) { model.revertConfig() }
                        .disabled(!model.configIsDirty || model.isBusy)
                    Spacer()
                }
                Text(model.configPath).font(TwinStyle.mono).foregroundStyle(.tertiary).textSelection(.enabled)
            }
        } else {
            Text(String(localized: "twins.config.unavailable", defaultValue: "config.json could not be read.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary)
        }
    }
}
