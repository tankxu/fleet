import CmuxTwins
import SwiftUI

/// The twin list. Rows are plain values; actions are closures (no store below `ForEach`).
struct TwinsListView: View {
    let rows: [TwinListRow]
    let registryIssue: TwinAdminIssue?
    let registryPath: String
    let isDevLocation: Bool
    let open: (String) -> Void
    let create: () -> Void
    let importTwin: () -> Void
    let refresh: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "twins.list.title", defaultValue: "Twins", bundle: .module)).font(TwinStyle.title)
                Spacer()
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "twins.common.refresh", defaultValue: "Refresh", bundle: .module))
                Button(action: importTwin) {
                    Label(String(localized: "twins.list.import", defaultValue: "Import", bundle: .module), systemImage: "square.and.arrow.down")
                        .font(TwinStyle.meta)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(String(localized: "twins.list.importHelp", defaultValue: "Register an existing twin without changing its config, secrets or tokens", bundle: .module))
                Button(action: create) {
                    Label(String(localized: "twins.list.new", defaultValue: "New Twin", bundle: .module), systemImage: "plus")
                        .font(TwinStyle.meta)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let registryIssue {
                        TwinMessageList(lines: [TwinIssueText.describe(registryIssue)])
                    }
                    if rows.isEmpty, registryIssue == nil {
                        VStack(spacing: 8) {
                            Image(systemName: "person.2.badge.gearshape").font(.system(size: 28)).foregroundStyle(.secondary)
                            Text(String(localized: "twins.list.empty", defaultValue: "No twins yet. Create one, or add it to the registry.", bundle: .module))
                                .font(TwinStyle.meta).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                    }
                    LazyVStack(spacing: 8) {
                        ForEach(rows) { row in
                            TwinListRowView(row: row, open: open)
                        }
                    }
                    Text(registryPath + (isDevLocation ? "  · " + String(localized: "twins.list.devRegistry", defaultValue: "dev build registry", bundle: .module) : ""))
                        .font(TwinStyle.mono).foregroundStyle(.tertiary).textSelection(.enabled)
                }
                .padding(14)
            }
        }
    }
}

/// One twin in the list.
struct TwinListRowView: View {
    let row: TwinListRow
    let open: (String) -> Void

    var body: some View {
        Button { open(row.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.entry.name).font(TwinStyle.emphasis)
                    Spacer()
                    if row.isLoading { ProgressView().controlSize(.mini) }
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                HStack(spacing: 10) {
                    TwinStatusBadge(color: runningColor, text: runningText)
                    TwinStatusBadge(color: row.launchdLoaded == true ? TwinStyle.ok : TwinStyle.idle,
                                    text: row.launchdLoaded == true
                                        ? String(localized: "twins.list.launchdLoaded", defaultValue: "launchd loaded", bundle: .module)
                                        : String(localized: "twins.list.launchdNotLoaded", defaultValue: "launchd not loaded", bundle: .module))
                }
                if !row.channels.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(row.channels.keys.sorted(), id: \.self) { channel in
                            TwinStatusBadge(color: row.channels[channel] == true ? TwinStyle.ok : TwinStyle.warn,
                                            text: TwinIssueText.channelName(channel))
                        }
                    }
                }
                Text(String(format: String(localized: "twins.list.slots", defaultValue: "Slots %@/%@ busy · %@ isolated", bundle: .module),
                            String(row.slotsBusy), String(row.slotsTotal), String(row.slotsIsolated)))
                    .font(TwinStyle.meta).foregroundStyle(row.slotsIsolated > 0 ? TwinStyle.warn : .secondary)
                if let task = row.latestTask {
                    Text("#\(task.id) · \(task.type) · \(task.status) · \(TwinDateText.string(task.createdAt))")
                        .font(TwinStyle.meta).foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "twins.list.noTasks", defaultValue: "No tasks yet", bundle: .module))
                        .font(TwinStyle.meta).foregroundStyle(.tertiary)
                }
                if let issue = row.issue {
                    Text(TwinIssueText.describe(issue)).font(TwinStyle.meta).foregroundStyle(TwinStyle.warn).lineLimit(2)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var runningColor: Color {
        switch row.healthResponding {
        case true: return TwinStyle.ok
        case false: return TwinStyle.bad
        default: return TwinStyle.idle
        }
    }

    private var runningText: String {
        switch row.healthResponding {
        case true: return String(localized: "twins.state.running", defaultValue: "Running", bundle: .module)
        case false: return String(localized: "twins.state.stopped", defaultValue: "Stopped", bundle: .module)
        default: return String(localized: "twins.state.unknown", defaultValue: "Checking…", bundle: .module)
        }
    }
}
