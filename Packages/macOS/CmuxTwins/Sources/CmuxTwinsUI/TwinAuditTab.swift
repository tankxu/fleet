import CmuxTwins
import SwiftUI

/// Audit: paged rows, filterable by kind; contents are filtered by the gatekeeper.
struct TwinAuditTab: View {
    @Bindable var model: TwinDetailModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    TwinChip(title: String(localized: "twins.audit.all", defaultValue: "All", bundle: .module), isOn: model.auditKind == nil) { model.auditKind = nil }
                    ForEach(model.auditKinds, id: \.self) { kind in
                        TwinChip(title: kind, isOn: model.auditKind == kind) { model.auditKind = kind }
                    }
                }
            }
            if model.auditRows.isEmpty {
                Text(model.state == .running
                     ? String(localized: "twins.audit.empty", defaultValue: "No rows on this page.", bundle: .module)
                     : String(localized: "twins.audit.offline", defaultValue: "The audit log is read through the gatekeeper and needs it running.", bundle: .module))
                    .font(TwinStyle.meta).foregroundStyle(.secondary)
            }
            TwinAuditRows(rows: model.auditRows)
            HStack {
                Button { model.auditPreviousPage() } label: { Label(String(localized: "twins.audit.prev", defaultValue: "Previous", bundle: .module), systemImage: "chevron.left") }
                    .disabled(!model.auditHasPrevious)
                Spacer()
                Button { model.auditNextPage() } label: { Label(String(localized: "twins.audit.next", defaultValue: "Next", bundle: .module), systemImage: "chevron.right") }
                    .disabled(!model.auditHasNext)
            }
            .controlSize(.small)
        }
    }
}

struct TwinAuditRows: View {
    let rows: [TwinAuditRow]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(row.id)").font(TwinStyle.mono).foregroundStyle(.tertiary)
                        Text(row.kind).font(TwinStyle.mono.weight(.semibold))
                        if let task = row.taskID { Text("#\(task)").font(TwinStyle.mono) }
                        Spacer()
                        Text(TwinDateText.string(row.timestamp)).font(TwinStyle.meta).foregroundStyle(.secondary)
                    }
                    if let line = [row.sender, row.command].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                        Text(line).font(TwinStyle.meta).foregroundStyle(.secondary)
                    }
                    if let content = row.content {
                        Text(content).font(TwinStyle.mono).lineLimit(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.035)))
            }
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
