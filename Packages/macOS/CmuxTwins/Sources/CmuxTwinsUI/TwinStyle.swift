import SwiftUI

/// Type scale and colors for the Twins pages, matching the Chief panel's.
struct TwinStyle {
    static let title = Font.system(size: 14, weight: .semibold)
    static let body = Font.system(size: 13)
    static let emphasis = Font.system(size: 13, weight: .semibold)
    static let meta = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let section = Font.system(size: 11, weight: .semibold)

    static let ok = Color.green
    static let warn = Color.orange
    static let bad = Color.red
    static let idle = Color.secondary
}

/// A small status dot with a label.
struct TwinStatusBadge: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(TwinStyle.meta)
        }
    }
}

/// A titled group box used by every tab.
struct TwinSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(TwinStyle.section)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }
}

/// A label/value row.
struct TwinKeyValue: View {
    let key: String
    let value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key).font(TwinStyle.meta).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            Text(value).font(mono ? TwinStyle.mono : TwinStyle.meta).textSelection(.enabled).lineLimit(3)
            Spacer(minLength: 0)
        }
    }
}

/// A capsule chip button (tabs, filters).
struct TwinChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TwinStyle.meta.weight(isOn ? .semibold : .regular))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(isOn ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)))
                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

/// A red or orange message block.
struct TwinMessageList: View {
    let lines: [String]
    var color: Color = TwinStyle.bad

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Label { Text(line).font(TwinStyle.meta).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    }
                    .foregroundStyle(color)
                }
            }
        }
    }
}

/// Edits a list of strings (groups, repos, identities): one text field per line, add and remove.
struct TwinStringListEditor: View {
    @Binding var items: [String]
    let placeholder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    TextField(placeholder, text: Binding(
                        get: { index < items.count ? items[index] : "" },
                        set: { if index < items.count { items[index] = $0 } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(TwinStyle.mono)
                    Button { if index < items.count { items.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help(String(localized: "twins.common.remove", defaultValue: "Remove", bundle: .module))
                }
            }
            Button { items.append("") } label: {
                Label(String(localized: "twins.common.add", defaultValue: "Add", bundle: .module), systemImage: "plus.circle")
                    .font(TwinStyle.meta)
            }
            .buttonStyle(.borderless)
        }
    }
}

/// Short date-time text.
struct TwinDateText {
    static func string(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
