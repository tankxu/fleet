import AppKit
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
                        TwinsEmptyState(create: create, importTwin: importTwin)
                    }
                    LazyVStack(spacing: 8) {
                        ForEach(rows) { row in
                            TwinListRowView(row: row, open: open)
                        }
                    }
                    TwinsGuide(registryPath: registryPath, isDevLocation: isDevLocation, startExpanded: rows.isEmpty)
                        .padding(.top, 6)
                }
                .padding(14)
            }
        }
    }
}

/// Shown when no twin is registered: what to do next, with both actions.
struct TwinsEmptyState: View {
    let create: () -> Void
    let importTwin: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.badge.gearshape").font(.system(size: 30)).foregroundStyle(.secondary)
            Text(String(localized: "twins.list.emptyTitle", defaultValue: "No twins yet", bundle: .module))
                .font(TwinStyle.emphasis)
            Text(String(localized: "twins.list.emptyBody", defaultValue: "Create a new twin, or import one that already runs on this Mac.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button(action: create) {
                    Label(String(localized: "twins.list.new", defaultValue: "New Twin", bundle: .module), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                Button(action: importTwin) {
                    Label(String(localized: "twins.list.import", defaultValue: "Import", bundle: .module), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

/// The guide at the bottom of the list: what a twin is and how to set one up.
struct TwinsGuide: View {
    let registryPath: String
    let isDevLocation: Bool
    @State private var isExpanded: Bool

    init(registryPath: String, isDevLocation: Bool, startExpanded: Bool) {
        self.registryPath = registryPath
        self.isDevLocation = isDevLocation
        _isExpanded = State(initialValue: startExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                TwinsGuideItem(number: 1,
                               title: String(localized: "twins.guide.what.title", defaultValue: "What a twin is", bundle: .module),
                               text: String(localized: "twins.guide.what.body", defaultValue: "A twin is a work-twin agent that runs on this Mac under launchd. It takes requests from LevelUp, Telegram or the local API and works on them in its own isolated slots.", bundle: .module))
                TwinsGuideItem(number: 2,
                               title: String(localized: "twins.guide.prepare.title", defaultValue: "Before you start", bundle: .module),
                               text: String(format: String(localized: "twins.guide.prepare.body", defaultValue: "Put the work-twin code in %@ and install Node. Have the tokens for the channels you want (LevelUp, Telegram, GitHub) ready.", bundle: .module), TwinRegistryEntry.defaultCodeDir))
                TwinsGuideItem(number: 3,
                               title: String(localized: "twins.guide.create.title", defaultValue: "New Twin", bundle: .module),
                               text: String(localized: "twins.guide.create.body", defaultValue: "Six steps: name, people and owner, permissions, GitHub repositories, channels and secrets, then create. Fleet writes the config and secrets, issues the admin token, and can start the twin for you.", bundle: .module))
                TwinsGuideItem(number: 4,
                               title: String(localized: "twins.guide.import.title", defaultValue: "Import", bundle: .module),
                               text: String(localized: "twins.guide.import.body", defaultValue: "Already running a twin? Import registers it here without changing its config, secrets or tokens.", bundle: .module))
                TwinsGuideItem(number: 5,
                               title: String(localized: "twins.guide.use.title", defaultValue: "Day to day", bundle: .module),
                               text: String(localized: "twins.guide.use.body", defaultValue: "Open a twin to see its status, tasks, slots and audit log, change its config and secrets, or restart it.", bundle: .module))
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "twins.guide.registry", defaultValue: "Registry file", bundle: .module) + (isDevLocation ? " · " + String(localized: "twins.list.devRegistry", defaultValue: "dev build registry", bundle: .module) : ""))
                        .font(TwinStyle.meta).foregroundStyle(.secondary)
                    Button(action: openRegistry) {
                        Label(registryPath, systemImage: "doc.text")
                            .font(TwinStyle.mono)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .help(String(localized: "twins.guide.openRegistry", defaultValue: "Open the registry file", bundle: .module))
                }
            }
            .padding(.top, 8)
        } label: {
            Label(String(localized: "twins.guide.title", defaultValue: "Guide", bundle: .module), systemImage: "book")
                .font(TwinStyle.section)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

extension TwinsGuide {
    /// Opens the registry file; before the first twin exists, shows its folder instead.
    private func openRegistry() {
        let url = URL(fileURLWithPath: registryPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

/// One numbered step of ``TwinsGuide``.
struct TwinsGuideItem: View {
    let number: Int
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(number))
                .font(TwinStyle.section).foregroundStyle(.secondary)
                .frame(width: 14, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TwinStyle.emphasis)
                Text(text).font(TwinStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
