#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
import SwiftUI

/// Chief's task list on the phone: each request with its status and result,
/// expandable into its timeline.
struct ChiefTasksListView: View {
    let tasks: [ChiefMobileTask]
    let isLoaded: Bool

    @State private var expanded: Set<String> = []

    var body: some View {
        if !isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if tasks.isEmpty {
            ContentUnavailableView(
                L10n.string("mobile.chief.tasks.emptyTitle", defaultValue: "No Tasks Yet"),
                systemImage: "checklist",
                description: Text(L10n.string(
                    "mobile.chief.tasks.empty",
                    defaultValue: "Requests you send Chief show up here, with what came of them."
                ))
            )
        } else {
            List {
                ForEach(tasks) { task in
                    ChiefTaskRowView(
                        task: task,
                        isExpanded: expanded.contains(task.id),
                        toggle: {
                            withAnimation(.snappy) {
                                if expanded.contains(task.id) { expanded.remove(task.id) } else { expanded.insert(task.id) }
                            }
                        }
                    )
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier("ChiefTasksList")
        }
    }
}

private struct ChiefTaskRowView: View {
    let task: ChiefMobileTask
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(ChiefTaskPresentation.color(task)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.title)
                            .font(.body.weight(.semibold))
                            .lineLimit(isExpanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 4) {
                            Text(ChiefTaskPresentation.label(task))
                                .foregroundStyle(ChiefTaskPresentation.color(task))
                            Text("·")
                            Text(task.updatedAt, style: .relative)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let result = task.result, !isExpanded {
                            Text(result)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    if let result = task.result {
                        section(L10n.string("mobile.chief.task.result", defaultValue: "Result"), result)
                    }
                    section(L10n.string("mobile.chief.task.request", defaultValue: "Request"), task.request)
                    ForEach(Array(task.events.enumerated()), id: \.offset) { _, event in
                        ChiefTaskEventView(event: event)
                    }
                }
                .padding(.leading, 19)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("ChiefTaskRow")
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.footnote).textSelection(.enabled)
        }
    }
}

private struct ChiefTaskEventView: View {
    let event: ChiefMobileTaskEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(event.date, format: .dateTime.hour().minute())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Image(systemName: ChiefTaskPresentation.symbol(event.kind))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(ChiefTaskPresentation.eventLabel(event.kind) + (event.detail.map { " · \($0)" } ?? ""))
                    .font(.caption.weight(.medium))
                if !event.text.isEmpty {
                    Text(event.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// Colors, labels and symbols for task rows (mirrors the Mac's Tasks tab).
enum ChiefTaskPresentation {
    static func color(_ task: ChiefMobileTask) -> Color {
        if task.isStale { return .gray }
        switch task.status {
        case "running": return .blue
        case "waiting": return .orange
        case "done": return .green
        case "failed": return .red
        default: return .gray
        }
    }

    static func label(_ task: ChiefMobileTask) -> String {
        if task.isStale {
            return L10n.string("mobile.chief.task.stale", defaultValue: "Maybe finished")
        }
        switch task.status {
        case "running": return L10n.string("mobile.chief.task.status.running", defaultValue: "Working")
        case "waiting": return L10n.string("mobile.chief.task.status.waiting", defaultValue: "Waiting for you")
        case "done": return L10n.string("mobile.chief.task.status.done", defaultValue: "Done")
        case "failed": return L10n.string("mobile.chief.task.status.failed", defaultValue: "Failed")
        default: return task.status
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "created", "userMessage": return "person.fill"
        case "dispatched": return "play.circle"
        case "told": return "text.bubble"
        case "report": return "envelope"
        case "agentFinished": return "checkmark.circle"
        case "agentNeedsInput": return "questionmark.circle"
        case "decision": return "hand.raised"
        case "answered": return "arrowshape.turn.up.left"
        case "status": return "flag"
        case "merged": return "arrow.triangle.merge"
        default: return "note.text"
        }
    }

    static func eventLabel(_ kind: String) -> String {
        switch kind {
        case "created": return L10n.string("mobile.chief.task.event.created", defaultValue: "Requested")
        case "userMessage": return L10n.string("mobile.chief.task.event.userMessage", defaultValue: "You added")
        case "dispatched": return L10n.string("mobile.chief.task.event.dispatched", defaultValue: "Started an agent")
        case "told": return L10n.string("mobile.chief.task.event.told", defaultValue: "Told the agent")
        case "report": return L10n.string("mobile.chief.task.event.report", defaultValue: "Report")
        case "agentFinished": return L10n.string("mobile.chief.task.event.agentFinished", defaultValue: "Agent finished")
        case "agentNeedsInput": return L10n.string("mobile.chief.task.event.agentNeedsInput", defaultValue: "Agent needs input")
        case "decision": return L10n.string("mobile.chief.task.event.decision", defaultValue: "Needs your decision")
        case "answered": return L10n.string("mobile.chief.task.event.answered", defaultValue: "You answered")
        case "status": return L10n.string("mobile.chief.task.event.status", defaultValue: "Status changed")
        case "merged": return L10n.string("mobile.chief.task.event.merged", defaultValue: "Merged a request")
        default: return L10n.string("mobile.chief.task.event.note", defaultValue: "Note")
        }
    }
}
#endif
