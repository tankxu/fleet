import AppKit
import CmuxChief
import SwiftUI

/// The Chief window's Tasks tab: every request the user made, newest first,
/// each expandable into its timeline.
struct ChiefTasksView: View {
    let tasks: [ChiefTask]
    let show: (String) -> Void
    let setStatus: (String, ChiefTask.Status) -> Void

    @State private var expanded: Set<String> = []

    var body: some View {
        if tasks.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checklist").font(.system(size: 28)).foregroundStyle(.secondary)
                Text(String(localized: "chief.tasks.empty", defaultValue: "Requests you send Chief show up here, with what came of them."))
                    .font(ChiefType.meta)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(tasks) { task in
                        ChiefTaskRow(
                            task: task,
                            isExpanded: expanded.contains(task.id),
                            now: Date(),
                            toggle: {
                                if expanded.contains(task.id) { expanded.remove(task.id) } else { expanded.insert(task.id) }
                            },
                            show: show,
                            setStatus: { status in setStatus(task.id, status) }
                        )
                    }
                }
                .padding(14)
            }
        }
    }
}

/// One task: status, title, time and result; expanded, the request and the timeline.
private struct ChiefTaskRow: View {
    let task: ChiefTask
    let isExpanded: Bool
    let now: Date
    let toggle: () -> Void
    let show: (String) -> Void
    let setStatus: (ChiefTask.Status) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(ChiefTaskStyle.color(task, now: now)).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.title)
                            .font(ChiefType.body.weight(.semibold))
                            .lineLimit(isExpanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text(ChiefTaskStyle.label(task, now: now))
                                .foregroundStyle(ChiefTaskStyle.color(task, now: now))
                            Text("·")
                            Text(task.updatedAt, style: .relative)
                        }
                        .font(ChiefType.meta)
                        .foregroundStyle(.secondary)
                        if let result = task.result, !isExpanded {
                            Text(result)
                                .font(ChiefType.meta)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let result = task.result {
                        ChiefTaskSection(title: String(localized: "chief.task.result", defaultValue: "Result"), text: result)
                    }
                    ChiefTaskSection(title: String(localized: "chief.task.request", defaultValue: "Request"), text: task.request)
                    ForEach(Array(task.events.enumerated()), id: \.offset) { _, event in
                        ChiefTaskEventRow(event: event, show: show)
                    }
                }
                .padding(.leading, 16)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contextMenu {
            if task.status.isOpen {
                Button(String(localized: "chief.task.markDone", defaultValue: "Mark as Done")) { setStatus(.done) }
                Button(String(localized: "chief.task.markFailed", defaultValue: "Mark as Failed")) { setStatus(.failed) }
            } else {
                Button(String(localized: "chief.task.reopen", defaultValue: "Reopen")) { setStatus(.running) }
            }
            Button(String(localized: "chief.task.dismiss", defaultValue: "Remove from List"), role: .destructive) {
                setStatus(.dismissed)
            }
        }
    }
}

private struct ChiefTaskSection: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(ChiefType.meta.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(ChiefType.meta).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One timeline step: time, what happened, and Show for a workspace.
private struct ChiefTaskEventRow: View {
    let event: ChiefTaskEvent
    let show: (String) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(event.date, format: .dateTime.hour().minute())
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .leading)
            Image(systemName: ChiefTaskStyle.symbol(event.kind))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(ChiefTaskStyle.eventLabel(event.kind) + (event.detail.map { " · \($0)" } ?? ""))
                    .font(ChiefType.meta.weight(.medium))
                if !event.text.isEmpty {
                    Text(event.text)
                        .font(ChiefType.meta)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let workspaceID = event.workspaceID {
                Button(String(localized: "chief.task.show", defaultValue: "Show")) { show(workspaceID) }
                    .buttonStyle(.link)
                    .font(ChiefType.meta)
            }
        }
    }
}

/// Colors, labels and symbols shared by the task rows.
enum ChiefTaskStyle {
    static func color(_ task: ChiefTask, now: Date) -> Color {
        if task.isStale(now: now) { return .gray }
        switch task.status {
        case .running: return .blue
        case .waiting: return .orange
        case .done: return .green
        case .failed: return .red
        case .dismissed, .merged: return .gray
        }
    }

    static func label(_ task: ChiefTask, now: Date) -> String {
        if task.isStale(now: now) {
            return String(localized: "chief.task.stale", defaultValue: "Maybe finished")
        }
        switch task.status {
        case .running: return String(localized: "chief.task.status.running", defaultValue: "Working")
        case .waiting: return String(localized: "chief.task.status.waiting", defaultValue: "Waiting for you")
        case .done: return String(localized: "chief.task.status.done", defaultValue: "Done")
        case .failed: return String(localized: "chief.task.status.failed", defaultValue: "Failed")
        case .dismissed, .merged: return ""
        }
    }

    static func symbol(_ kind: ChiefTaskEvent.Kind) -> String {
        switch kind {
        case .created, .userMessage: return "person.fill"
        case .dispatched: return "play.circle"
        case .told: return "text.bubble"
        case .report: return "envelope"
        case .agentFinished: return "checkmark.circle"
        case .agentNeedsInput: return "questionmark.circle"
        case .decision: return "hand.raised"
        case .answered: return "arrowshape.turn.up.left"
        case .status: return "flag"
        case .note: return "note.text"
        case .merged: return "arrow.triangle.merge"
        }
    }

    static func eventLabel(_ kind: ChiefTaskEvent.Kind) -> String {
        switch kind {
        case .created: return String(localized: "chief.task.event.created", defaultValue: "Requested")
        case .userMessage: return String(localized: "chief.task.event.userMessage", defaultValue: "You added")
        case .dispatched: return String(localized: "chief.task.event.dispatched", defaultValue: "Started an agent")
        case .told: return String(localized: "chief.task.event.told", defaultValue: "Told the agent")
        case .report: return String(localized: "chief.task.event.report", defaultValue: "Report")
        case .agentFinished: return String(localized: "chief.task.event.agentFinished", defaultValue: "Agent finished")
        case .agentNeedsInput: return String(localized: "chief.task.event.agentNeedsInput", defaultValue: "Agent needs input")
        case .decision: return String(localized: "chief.task.event.decision", defaultValue: "Needs your decision")
        case .answered: return String(localized: "chief.task.event.answered", defaultValue: "You answered")
        case .status: return String(localized: "chief.task.event.status", defaultValue: "Status changed")
        case .note: return String(localized: "chief.task.event.note", defaultValue: "Note")
        case .merged: return String(localized: "chief.task.event.merged", defaultValue: "Merged a request")
        }
    }
}
