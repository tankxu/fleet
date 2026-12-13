import CmuxTwins
import SwiftUI

/// The Chief panel's "Twins" page: list, detail or wizard.
///
/// ```swift
/// TwinsAdminView(model: twinsModel)
/// ```
public struct TwinsAdminView: View {
    @Bindable var model: TwinsAdminModel

    /// Creates the view.
    public init(model: TwinsAdminModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            switch model.route {
            case .list:
                TwinsListView(
                    rows: model.rows,
                    registryIssue: model.registryIssue,
                    registryPath: model.registryPath,
                    isDevLocation: model.isDevLocation,
                    open: { [weak model] id in model?.open(id) },
                    create: { [weak model] in model?.startWizard() },
                    importTwin: { [weak model] in model?.startImport() },
                    refresh: { [weak model] in model?.refresh() }
                )
            case .detail:
                if let detail = model.detail {
                    TwinDetailView(model: detail, back: { [weak model] in model?.showList() })
                }
            case .wizard:
                if let wizard = model.wizard {
                    TwinWizardView(model: wizard, close: { [weak model] in model?.showList() })
                }
            case .importTwin:
                if let importer = model.importer {
                    TwinImportView(model: importer, close: { [weak model] in model?.showList() })
                }
            }
        }
        .onAppear { model.refresh() }
        .onDisappear { model.suspend() }
    }
}
