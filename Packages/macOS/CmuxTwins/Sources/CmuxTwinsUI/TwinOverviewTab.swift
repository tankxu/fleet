import CmuxTwins
import SwiftUI

/// Overview: gatekeeper state, channels, ancestor check, alerts, start/stop/restart.
struct TwinOverviewTab: View {
    @Bindable var model: TwinDetailModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let failure = model.integrityProblems {
                TwinSection(title: String(localized: "twins.overview.integrity", defaultValue: "Gatekeeper integrity check", bundle: .module)) {
                    Text(TwinIssueText.integrityHeadline(failure))
                        .font(TwinStyle.meta).foregroundStyle(TwinStyle.bad).fixedSize(horizontal: false, vertical: true)
                    TwinMessageList(lines: Array(failure.problems.prefix(20)))
                }
            }
            TwinSection(title: String(localized: "twins.overview.gatekeeper", defaultValue: "Gatekeeper", bundle: .module)) {
                TwinStatusBadge(color: stateColor, text: stateText).font(TwinStyle.emphasis)
                if let health = model.health {
                    TwinKeyValue(key: "pid", value: health.pid.map(String.init) ?? "—", mono: true)
                    TwinKeyValue(key: String(localized: "twins.overview.started", defaultValue: "Started", bundle: .module), value: TwinDateText.string(health.startedAt))
                    TwinKeyValue(key: String(localized: "twins.overview.version", defaultValue: "Version", bundle: .module), value: health.version ?? "—", mono: true)
                    TwinKeyValue(key: String(localized: "twins.overview.active", defaultValue: "Active tasks", bundle: .module), value: String(health.activeTasks))
                }
                if let launchd = model.launchdState {
                    TwinKeyValue(key: "launchd", value: model.entry.launchdLabel + " · " + (launchd.loaded
                        ? String(localized: "twins.overview.loaded", defaultValue: "loaded", bundle: .module) + (launchd.state.map { " (\($0))" } ?? "")
                        : launchd.plistExists
                            ? String(localized: "twins.overview.notLoaded", defaultValue: "not loaded", bundle: .module)
                            : String(localized: "twins.overview.noPlist", defaultValue: "no plist", bundle: .module)), mono: true)
                }
                TwinKeyValue(key: String(localized: "twins.overview.runtime", defaultValue: "Runtime dir", bundle: .module), value: model.entry.runtimeDir, mono: true)
                HStack(spacing: 8) {
                    Button(String(localized: "twins.overview.start", defaultValue: "Start", bundle: .module)) { model.start() }
                        .disabled(model.isBusy || model.state == .running)
                    Button(String(localized: "twins.overview.stop", defaultValue: "Stop", bundle: .module)) { model.stop() }
                        .disabled(model.isBusy || model.launchdState?.loaded != true)
                    Button(String(localized: "twins.overview.restart", defaultValue: "Restart", bundle: .module)) { model.restart() }
                        .disabled(model.isBusy || model.launchdState?.loaded != true)
                }
                .controlSize(.small)
                if let diff = model.pendingPlistDiff {
                    TwinPlistDiffView(diff: diff, confirm: { model.confirmPlistReplace() }, cancel: { model.cancelPlistReplace() })
                }
            }
            if !model.codeProblems.isEmpty {
                TwinSection(title: String(localized: "twins.overview.codeCheck", defaultValue: "Code directory check", bundle: .module)) {
                    Text(String(localized: "twins.overview.codeUntrusted", defaultValue: "Scripts will not run: someone other than you could modify the code, a directory above it, or node.", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(TwinStyle.bad).fixedSize(horizontal: false, vertical: true)
                    TwinMessageList(lines: model.codeProblems.prefix(20).map(TwinIssueText.describe))
                    TwinKeyValue(key: "codeDir", value: model.entry.codeDir, mono: true)
                }
            }
            if !model.startupAlerts.isEmpty {
                TwinSection(title: String(localized: "twins.overview.startupAlerts", defaultValue: "Why the gatekeeper is not running", bundle: .module)) {
                    Text(String(localized: "twins.overview.startupAlertsHint", defaultValue: "launchd has the job loaded but it is not running. Last lines of state/ALERT:", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(TwinStyle.warn).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(model.startupAlerts.enumerated()), id: \.offset) { _, line in
                        Text(line).font(TwinStyle.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let check = model.configCheck, !check.ok || !check.warnings.isEmpty {
                TwinSection(title: String(localized: "twins.overview.configCheck", defaultValue: "Config check", bundle: .module)) {
                    TwinMessageList(lines: check.errors)
                    TwinMessageList(lines: check.warnings, color: TwinStyle.warn)
                }
            }
            TwinSection(title: String(localized: "twins.overview.channels", defaultValue: "Channels", bundle: .module)) {
                if let channels = model.health?.channels, !channels.isEmpty {
                    ForEach(channels.keys.sorted(), id: \.self) { id in
                        TwinStatusBadge(color: channels[id] == true ? TwinStyle.ok : TwinStyle.warn,
                                        text: TwinIssueText.channelName(id) + " · " + (channels[id] == true
                                            ? String(localized: "twins.overview.ready", defaultValue: "ready", bundle: .module)
                                            : String(localized: "twins.overview.notReady", defaultValue: "not ready", bundle: .module)))
                    }
                } else {
                    Text(String(localized: "twins.overview.channelsUnknown", defaultValue: "Shown while the gatekeeper is running.", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(.secondary)
                }
            }
            TwinSection(title: String(localized: "twins.overview.ancestors", defaultValue: "Ancestor directory check", bundle: .module)) {
                if let ancestors = model.health?.ancestors {
                    TwinStatusBadge(color: ancestors.ok ? TwinStyle.ok : TwinStyle.bad,
                                    text: ancestors.ok
                                        ? String(localized: "twins.overview.ancestorsOK", defaultValue: "Passed", bundle: .module)
                                        : String(format: String(localized: "twins.overview.ancestorsBad", defaultValue: "%@ problems — sessions will be refused", bundle: .module), String(ancestors.count)))
                    TwinMessageList(lines: ancestors.problems)
                } else {
                    let problems = Array(Set(model.slots.flatMap(\.ancestorProblems))).sorted()
                    if problems.isEmpty {
                        Text(String(localized: "twins.overview.channelsUnknown", defaultValue: "Shown while the gatekeeper is running.", bundle: .module))
                            .font(TwinStyle.meta).foregroundStyle(.secondary)
                    } else {
                        TwinMessageList(lines: problems)
                    }
                }
            }
            TwinSection(title: String(localized: "twins.overview.alerts", defaultValue: "Recent alerts", bundle: .module)) {
                if model.alerts.isEmpty {
                    Text(model.state == .running
                         ? String(localized: "twins.overview.noAlerts", defaultValue: "No alerts.", bundle: .module)
                         : String(localized: "twins.overview.alertsOffline", defaultValue: "Alerts are read through the gatekeeper (filtered) and need it running.", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(model.alerts.suffix(10).enumerated()), id: \.offset) { _, line in
                        Text(line).font(TwinStyle.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var stateColor: Color {
        switch model.state {
        case .running: return TwinStyle.ok
        case .stopped: return TwinStyle.idle
        case .configError: return TwinStyle.bad
        case .unknown: return TwinStyle.idle
        }
    }

    private var stateText: String {
        switch model.state {
        case .running: return String(localized: "twins.state.running", defaultValue: "Running", bundle: .module)
        case .stopped: return String(localized: "twins.state.stopped", defaultValue: "Stopped", bundle: .module)
        case .configError: return String(localized: "twins.state.configError", defaultValue: "Config error", bundle: .module)
        case .unknown: return String(localized: "twins.state.unknown", defaultValue: "Checking…", bundle: .module)
        }
    }
}

/// A differing launchd plist: show the diff, replace only after confirmation.
struct TwinPlistDiffView: View {
    let diff: [String]
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "twins.plist.different", defaultValue: "A different launchd plist already exists for this label. Replace it?", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(TwinStyle.warn)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(diff.enumerated()), id: \.offset) { _, line in
                        Text(line).font(TwinStyle.mono).foregroundStyle(line.hasPrefix("+") ? TwinStyle.ok : TwinStyle.bad)
                    }
                }
            }
            .frame(maxHeight: 120)
            HStack {
                Button(String(localized: "twins.plist.replace", defaultValue: "Replace", bundle: .module), role: .destructive, action: confirm)
                Button(String(localized: "twins.common.cancel", defaultValue: "Cancel", bundle: .module), action: cancel)
            }
            .controlSize(.small)
        }
    }
}
