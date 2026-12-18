import CmuxTwins
import SwiftUI

/// Tasks: number, type, initiator, status, slot, times, filtered summary; expands to the transcript path.
struct TwinTasksTab: View {
    let tasks: [TwinTaskSummary]
    let transcript: (TwinTaskSummary) -> String?
    @State private var expanded: Set<Int> = []

    var body: some View {
        if tasks.isEmpty {
            Text(String(localized: "twins.tasks.empty", defaultValue: "No tasks yet.", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(tasks) { task in
                    TwinTaskRow(task: task, transcript: transcript(task), isExpanded: expanded.contains(task.id)) {
                        if expanded.contains(task.id) { expanded.remove(task.id) } else { expanded.insert(task.id) }
                    }
                }
            }
        }
    }
}

struct TwinTaskRow: View {
    let task: TwinTaskSummary
    let transcript: String?
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("#\(task.id)").font(TwinStyle.mono.weight(.semibold))
                    Text(task.type).font(TwinStyle.meta)
                    if let args = task.argsText { Text(args).font(TwinStyle.mono).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    TwinStatusBadge(color: Self.color(task.status), text: task.status)
                }
                Text([task.initiator, task.slot, TwinDateText.string(task.createdAt) + " → " + TwinDateText.string(task.finishedAt)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
                if let summary = task.summary, !summary.isEmpty {
                    Text(summary).font(TwinStyle.meta).lineLimit(isExpanded ? nil : 2).fixedSize(horizontal: false, vertical: true)
                }
                if isExpanded {
                    TwinKeyValue(key: "session_id", value: task.sessionID ?? "—", mono: true)
                    TwinKeyValue(key: String(localized: "twins.tasks.transcript", defaultValue: "Transcript", bundle: .module),
                                 value: transcript ?? String(localized: "twins.tasks.noTranscript", defaultValue: "unknown (no slot or session id)", bundle: .module), mono: true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func color(_ status: String) -> Color {
        switch status {
        case "done", "delivered", "finished": return TwinStyle.ok
        case "running", "starting", "supplementing", "delivering": return .blue
        case "failed", "error", "timeout", "cancelled", "refused": return TwinStyle.bad
        default: return TwinStyle.idle
        }
    }
}
