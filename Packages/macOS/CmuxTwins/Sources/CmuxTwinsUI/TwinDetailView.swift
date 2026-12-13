import CmuxTwins
import SwiftUI

/// One twin: header, six tabs, and the selected tab's content.
struct TwinDetailView: View {
    @Bindable var model: TwinDetailModel
    let back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "twins.common.back", defaultValue: "Back", bundle: .module))
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.entry.name).font(TwinStyle.title).lineLimit(1)
                    Text(model.entry.id + " · 127.0.0.1:" + String(model.entry.apiPort)).font(TwinStyle.meta).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button { model.refreshCurrentTab() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "twins.common.refresh", defaultValue: "Refresh", bundle: .module))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TwinDetailModel.Tab.allCases, id: \.self) { tab in
                        TwinChip(title: Self.title(tab), isOn: model.tab == tab) { model.tab = tab }
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 8)
            Divider()
            if model.restartPending {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(TwinStyle.warn)
                    Text(String(localized: "twins.restart.pending", defaultValue: "The gatekeeper must restart for these changes to take effect.", bundle: .module))
                        .font(TwinStyle.meta).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(String(localized: "twins.overview.restart", defaultValue: "Restart", bundle: .module)) { model.restart() }
                        .controlSize(.small)
                        .disabled(model.isBusy)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(TwinStyle.warn.opacity(0.08))
            }
            if model.issue != nil || model.notice != nil {
                TwinNoticeBar(issue: model.issue, notice: model.notice, dismiss: { model.issue = nil; model.notice = nil })
            }
            ScrollView {
                Group {
                    switch model.tab {
                    case .overview: TwinOverviewTab(model: model)
                    case .config: TwinConfigTab(model: model)
                    case .tasks: TwinTasksTab(tasks: model.tasks, transcript: { [weak model] in model?.transcriptPath(for: $0) })
                    case .audit: TwinAuditTab(model: model)
                    case .slots: TwinSlotsTab(slots: model.slots, unisolate: { [weak model] in model?.unisolate($0) })
                    case .secrets: TwinSecretsTab(model: model)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    static func title(_ tab: TwinDetailModel.Tab) -> String {
        switch tab {
        case .overview: return String(localized: "twins.tab.overview", defaultValue: "Overview", bundle: .module)
        case .config: return String(localized: "twins.tab.config", defaultValue: "Config", bundle: .module)
        case .tasks: return String(localized: "twins.tab.tasks", defaultValue: "Tasks", bundle: .module)
        case .audit: return String(localized: "twins.tab.audit", defaultValue: "Audit", bundle: .module)
        case .slots: return String(localized: "twins.tab.slots", defaultValue: "Slots", bundle: .module)
        case .secrets: return String(localized: "twins.tab.secrets", defaultValue: "Secrets & Channels", bundle: .module)
        }
    }
}

/// The issue or notice strip under the tabs.
struct TwinNoticeBar: View {
    let issue: TwinAdminIssue?
    let notice: TwinDetailModel.Notice?
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isProblem ? (issue != nil ? TwinStyle.bad : TwinStyle.warn) : TwinStyle.ok)
            Text(text).font(TwinStyle.meta).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background((isProblem ? (issue != nil ? TwinStyle.bad : TwinStyle.warn) : TwinStyle.ok).opacity(0.08))
    }

    /// An error, or an action the script refused (e.g. isolation kept).
    private var isProblem: Bool {
        if issue != nil { return true }
        if case .unisolate(_, let outcome)? = notice, case .released = outcome { return false }
        if case .unisolate? = notice { return true }
        if case .launchd(let state)? = notice { return !state.running }
        return false
    }

    /// The action's outcome first, then any problem from the refresh that followed it.
    private var text: String {
        [noticeText, issue.map(TwinIssueText.describe)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var noticeText: String? {
        switch notice {
        case .savedRestartNeeded?: return String(localized: "twins.notice.saved", defaultValue: "Saved. Restart the gatekeeper for it to take effect.", bundle: .module)
        case .secretSaved(let field)?: return String(format: String(localized: "twins.notice.secretSaved", defaultValue: "%@ saved.", bundle: .module), TwinIssueText.secretName(field))
        case .secretRevoked(let field)?: return String(format: String(localized: "twins.notice.secretRevoked", defaultValue: "%@ deleted and its channel turned off. Also revoke it on the provider's side; the running gatekeeper keeps it until restarted.", bundle: .module), TwinIssueText.secretName(field))
        case .tokenRevoked(let name)?: return String(format: String(localized: "twins.notice.tokenRevoked", defaultValue: "Token “%@” revoked.", bundle: .module), name)
        case .ownerTokenStored?: return String(localized: "twins.notice.ownerToken", defaultValue: "Admin token stored in the keychain. Restart the gatekeeper if api:fleet-admin was just added.", bundle: .module)
        case .unisolate(let slot, let outcome)?: return TwinIssueText.describe(outcome, slot: slot)
        case .launchd(let state)?: return state.running
            ? String(localized: "twins.notice.started", defaultValue: "Gatekeeper is running.", bundle: .module)
            : String(localized: "twins.notice.notRunning", defaultValue: "Gatekeeper is not running.", bundle: .module)
        case nil: return nil
        }
    }
}
