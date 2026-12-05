import CmuxChief
import SwiftUI

/// What the board's Chief badge shows: rows that arrived while the Chief window
/// was hidden. A separate, narrow observable so the board re-renders when the
/// count changes, not on every streamed token ``ChiefService`` publishes.
@MainActor
final class ChiefUnreadIndicator: ObservableObject {
    static let shared = ChiefUnreadIndicator()

    @Published private(set) var count = 0
    /// A one-line excerpt of the newest unread row.
    @Published private(set) var preview = ""

    static let previewLength = 48

    func update(count: Int, newest: ChiefEntry?) {
        if self.count != count { self.count = count }
        if count == 0 {
            if !preview.isEmpty { preview = "" }
        } else if let newest {
            let excerpt = Self.excerpt(of: newest)
            if excerpt != preview { preview = excerpt }
        }
    }

    /// The first line of a row's text, without a choices block, trimmed.
    nonisolated static func excerpt(of entry: ChiefEntry) -> String {
        let text = entry.kind == .chief ? ChiefChoices.parse(entry.text).body : entry.text
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        guard line.count > previewLength else { return line }
        return String(line.prefix(previewLength - 1)) + "…"
    }
}

/// Chief's unread badge at the bottom of the board, beside the page bar (or in
/// its place when there is one page). Drawn like the page bar: the same glass
/// capsule, height, type and resting opacity. A click opens Chief, which clears it.
struct FleetChiefUnreadBadge: View {
    let count: Int
    let preview: String
    let colorScheme: ColorScheme
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                ChiefStar()
                    .fill(Color.primary.opacity(0.9))
                    .frame(width: 11, height: 11)
                Text(verbatim: "\(count)")
                    .cmuxFont(size: 11, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(Color.primary.opacity(0.9))
                if !preview.isEmpty {
                    Text(preview)
                        .cmuxFont(size: 11, weight: .medium)
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .lineLimit(1)
                        .frame(maxWidth: 260, alignment: .leading)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 20)
            .background(Capsule().fill(colorScheme == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .frame(height: FleetCanvasPageBar.height)
        .background { FleetCanvasPageBarGlass(colorScheme: colorScheme) }
        .opacity(isHovered ? 1 : FleetCanvasPageBar.restingOpacity)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        .safeHelp(String(
            format: String(localized: "chief.unread.help", defaultValue: "%lld new from Chief. Click to open Chief."),
            count
        ))
        .accessibilityLabel(String(
            format: String(localized: "chief.unread.accessibility", defaultValue: "Chief, %lld unread"),
            count
        ))
        .accessibilityIdentifier("FleetChiefUnreadBadge")
        .environment(\.colorScheme, colorScheme)
    }
}
