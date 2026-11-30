import AppKit
import SwiftUI

/// What the page bar shows for one page.
struct FleetCanvasPageBarItem: Equatable, Identifiable {
    let id: UUID
    /// 1-based position, which is also the page's label.
    let number: Int
}

/// Floating glass capsule at the bottom of the board for paging between boards.
///
/// Holds values and closures only, so nothing here observes the tab manager.
/// Each page chip is also a drop target: dropping a card's header on it moves
/// that workspace to the page.
struct FleetCanvasPageBar: View {
    let items: [FleetCanvasPageBarItem]
    let selectedPageId: UUID
    let colorScheme: ColorScheme
    let onSelect: (UUID) -> Void
    let onAdd: () -> Void
    let onRemove: (UUID) -> Void
    let onDropWorkspace: (UUID, UUID) -> Void

    static let height: CGFloat = 28

    /// Resting opacity: the bar sits over live terminals, so it stays faint until
    /// the pointer comes to it.
    private static let restingOpacity: Double = 0.4

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                FleetCanvasPageChip(
                    item: item,
                    isSelected: item.id == selectedPageId,
                    canRemove: items.count > 1,
                    colorScheme: colorScheme,
                    onSelect: { onSelect(item.id) },
                    onRemove: { onRemove(item.id) },
                    onDropWorkspace: { workspaceId in onDropWorkspace(workspaceId, item.id) }
                )
            }
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .cmuxFont(size: 11, weight: .semibold)
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .safeHelp(String(localized: "fleetCanvas.pages.newPage", defaultValue: "New Page"))
            .accessibilityIdentifier("FleetCanvasNewPageButton")
        }
        .padding(.horizontal, 4)
        .frame(height: Self.height)
        .background { FleetCanvasPageBarGlass(colorScheme: colorScheme) }
        .opacity(isHovered ? 1 : Self.restingOpacity)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        // The panel's own environment follows the system appearance; the bar
        // must follow the terminal theme like the rest of the board.
        .environment(\.colorScheme, colorScheme)
    }
}

/// Liquid glass behind the page bar, so it floats over the board instead of
/// reading as a toolbar row.
private struct FleetCanvasPageBarGlass: View {
    let colorScheme: ColorScheme

    var body: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Capsule()
                .fill(Color.clear)
                .glassEffect(.regular, in: Capsule())
                .environment(\.colorScheme, colorScheme)
        } else {
            fallback
        }
#else
        fallback
#endif
    }

    private var fallback: some View {
        FleetCanvasVisualEffectBackground(
            material: colorScheme == .light ? .popover : .hudWindow,
            colorScheme: colorScheme,
            cornerRadius: Self.fallbackCornerRadius
        )
        .clipShape(Capsule())
    }

    private static let fallbackCornerRadius: CGFloat = FleetCanvasPageBar.height / 2
}

private struct FleetCanvasPageChip: View {
    let item: FleetCanvasPageBarItem
    let isSelected: Bool
    let canRemove: Bool
    let colorScheme: ColorScheme
    let onSelect: () -> Void
    let onRemove: () -> Void
    let onDropWorkspace: (UUID) -> Void

    @State private var isDropTargeted = false

    var body: some View {
        Button(action: onSelect) {
            Text("\(item.number)")
                .cmuxFont(size: 11, weight: isSelected ? .semibold : .medium, monospacedDigit: true)
                .padding(.horizontal, 8)
                .frame(minWidth: 26, minHeight: 20)
            .foregroundStyle(Color.primary.opacity(isSelected ? 0.9 : 0.5))
            .background(Capsule().fill(fill))
            .overlay {
                if isDropTargeted {
                    Capsule().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .safeHelp(
            String(
                format: String(localized: "fleetCanvas.pages.pageHelp", defaultValue: "Page %lld"),
                item.number
            )
        )
        .accessibilityIdentifier("FleetCanvasPageChip\(item.number)")
        .contextMenu {
            Button(String(localized: "fleetCanvas.pages.deletePage", defaultValue: "Delete Page"), action: onRemove)
                .disabled(!canRemove)
        }
        .onDrop(of: SidebarTabDragPayload.dropContentTypes, isTargeted: $isDropTargeted) { _ in
            let raw = NSPasteboard(name: .drag).string(
                forType: NSPasteboard.PasteboardType(SidebarTabDragPayload.typeIdentifier)
            )
            guard let workspaceId = SidebarTabDragPayload.workspaceId(fromPasteboardString: raw) else {
                return false
            }
            onDropWorkspace(workspaceId)
            return true
        }
    }

    /// A quiet neutral lift rather than the accent: the bar floats over live
    /// terminals and should not compete with them for attention.
    private var fill: Color {
        guard isSelected else { return .clear }
        return colorScheme == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.12)
    }
}
