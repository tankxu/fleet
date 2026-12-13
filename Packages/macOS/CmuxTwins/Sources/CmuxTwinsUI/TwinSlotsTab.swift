import CmuxTwins
import SwiftUI

/// Slots: busy, running task and session, isolation (with reason) and trust; isolated slots can be released.
struct TwinSlotsTab: View {
    let slots: [TwinSlotStatus]
    let unisolate: (TwinSlotStatus) -> Void
    @State private var confirming: TwinSlotStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if slots.isEmpty {
                Text(String(localized: "twins.slots.empty", defaultValue: "No slots reported.", bundle: .module)).font(TwinStyle.meta).foregroundStyle(.secondary)
            }
            if slots.contains(where: \.isMissing) {
                TwinMessageList(lines: [String(localized: "twins.slots.missing", defaultValue: "Some slots do not exist yet: run install-profiles.sh for this twin.", bundle: .module)], color: TwinStyle.warn)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(slots) { slot in
                    TwinSlotRow(slot: slot, release: { confirming = slot })
                }
            }
        }
        .confirmationDialog(
            String(localized: "twins.slots.confirmTitle", defaultValue: "Lift isolation?", bundle: .module),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { slot in
            Button(String(localized: "twins.slots.release", defaultValue: "Lift Isolation", bundle: .module)) { unisolate(slot) }
            Button(String(localized: "twins.common.cancel", defaultValue: "Cancel", bundle: .module), role: .cancel) {}
        } message: { _ in
            Text(String(localized: "twins.slots.confirmBody", defaultValue: "The script first checks that no claude process for this slot's session is left, and refuses if it cannot confirm that.", bundle: .module))
        }
    }
}

struct TwinSlotRow: View {
    let slot: TwinSlotStatus
    let release: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(TwinIssueText.profileName(slot.profile) + " / " + slot.slot).font(TwinStyle.emphasis)
                Spacer()
                TwinStatusBadge(color: slot.busy ? .blue : TwinStyle.idle,
                                text: slot.busy
                                    ? String(localized: "twins.slots.busyWord", defaultValue: "busy", bundle: .module)
                                    : String(localized: "twins.slots.free", defaultValue: "free", bundle: .module))
            }
            if let task = slot.taskID {
                TwinKeyValue(key: String(localized: "twins.slots.task", defaultValue: "Task", bundle: .module),
                             value: "#\(task) " + [slot.taskType, slot.taskStatus].compactMap { $0 }.joined(separator: " · "))
            }
            if let session = slot.sessionID { TwinKeyValue(key: "session_id", value: session, mono: true) }
            HStack(spacing: 10) {
                TwinStatusBadge(color: slot.trusted == true ? TwinStyle.ok : TwinStyle.warn,
                                text: slot.trusted == true
                                    ? String(localized: "twins.slots.trusted", defaultValue: "Trusted by Claude Code", bundle: .module)
                                    : slot.trusted == false
                                        ? String(localized: "twins.slots.untrusted", defaultValue: "Not trusted yet", bundle: .module)
                                        : String(localized: "twins.slots.trustUnknown", defaultValue: "Trust unknown", bundle: .module))
                if slot.isolated {
                    TwinStatusBadge(color: TwinStyle.bad, text: String(localized: "twins.slots.isolated", defaultValue: "Isolated", bundle: .module) + (slot.isolatedReason.map { ": \($0)" } ?? ""))
                }
            }
            TwinMessageList(lines: slot.ancestorProblems, color: TwinStyle.warn)
            if slot.isolated {
                Button(String(localized: "twins.slots.release", defaultValue: "Lift Isolation", bundle: .module), action: release).controlSize(.small)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }
}
