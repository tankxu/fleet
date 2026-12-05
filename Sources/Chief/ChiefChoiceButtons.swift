import SwiftUI

/// The options a Chief reply offers (a ```choices block), as buttons under
/// the reply. A click sends the option as the user's next message; afterwards
/// the picked option stays highlighted and every button is disabled. They are
/// also disabled once the user has answered in their own words. Values only
/// (no store reference): rows sit below the transcript's LazyVStack.
struct ChiefChoiceButtons: View {
    let options: [String]
    /// The option the user picked, if any.
    let chosen: String?
    /// The user has moved on (picked, or wrote a later message).
    let isClosed: Bool
    let choose: (String) -> Void

    var body: some View {
        ChiefFlowLayout(spacing: 6) {
            ForEach(options, id: \.self) { option in
                ChiefChoiceButton(
                    title: option,
                    state: chosen == option ? .chosen : (isClosed || chosen != nil ? .closed : .open)
                ) {
                    choose(option)
                }
            }
        }
    }
}

private struct ChiefChoiceButton: View {
    enum State { case open, chosen, closed }

    let title: String
    let state: State
    let action: () -> Void
    @SwiftUI.State private var hovering = false

    var body: some View {
        let accent = cmuxAccentColor()
        Button(action: action) {
            HStack(spacing: 5) {
                if state == .chosen {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(ChiefType.body)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .foregroundStyle(foreground(accent))
            .background(background(accent), in: Capsule())
            .overlay(Capsule().strokeBorder(border(accent), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(state != .open)
        .onHover { hovering = $0 && state == .open }
        .help(state == .open
              ? String(localized: "chief.choice.help", defaultValue: "Send this as your reply")
              : "")
        .accessibilityAddTraits(state == .chosen ? .isSelected : [])
    }

    private func foreground(_ accent: Color) -> Color {
        switch state {
        case .open: return accent
        case .chosen: return .white
        case .closed: return .secondary.opacity(0.7)
        }
    }

    private func background(_ accent: Color) -> Color {
        switch state {
        case .open: return accent.opacity(hovering ? 0.18 : 0.08)
        case .chosen: return accent.opacity(0.9)
        case .closed: return Color.primary.opacity(0.04)
        }
    }

    private func border(_ accent: Color) -> Color {
        switch state {
        case .open: return accent.opacity(0.45)
        case .chosen: return .clear
        case .closed: return Color.primary.opacity(0.1)
        }
    }
}

/// Lays children out left to right, wrapping to a new row when one does not fit.
struct ChiefFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews: subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width {
                // Too wide for a row of its own: measure it wrapped to the row.
                size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
                size.width = min(size.width, width)
            }
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            row.sizes.append(size)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
