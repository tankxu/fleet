import AppKit
import CmuxAppKitSupportUI
import SwiftUI

/// One workspace on the fleet canvas: a status header over the workspace's live
/// panel content.
///
/// Cards stay close to opaque while the board behind them is glass. That
/// contrast is the board's depth cue, and it is what keeps terminal text
/// readable over a translucent window.
///
/// Equatable so a board pass only re-evaluates the cards whose inputs changed:
/// switching workspaces touches two cards, not all of them. Closures are excluded
/// on purpose because the board rebuilds them every pass, which means a closure
/// must read live state when called rather than capture it when created.
struct FleetWorkspaceCard: View, Equatable {
    let workspace: Workspace
    let isSelected: Bool
    let appearance: WindowAppearanceSnapshot
    let size: CGSize
    let dropEdge: FleetCanvasLayoutEdge?
    /// Whether this card is part of the multi-selection used for grouping.
    let isMultiSelected: Bool
    /// Whether this card sits in a group it could leave.
    let isInGroup: Bool
    /// Number of cards in the multi-selection, for the menu's wording.
    let multiSelectionCount: Int
    /// Pages on the board and the one holding this card, for Move to Page.
    let pageCount: Int
    let pageIndex: Int
    let onSelect: () -> Void
    /// Adds or removes this card from the multi-selection.
    let onToggleMultiSelection: () -> Void
    /// Groups the current multi-selection along `axis`.
    let onGroupSelection: (FleetCanvasSplitAxis) -> Void
    /// Lifts this card out of its group.
    let onExitGroup: () -> Void
    /// Commits a rename. `nil` clears the custom title so the card goes back to
    /// deriving its own.
    let onRenameCommit: (String?) -> Void
    /// Closes the workspace, through the same confirmation path every other close
    /// entry point uses.
    let onRequestClose: () -> Void
    /// Moves this workspace to the page at an index, or to a new page for `nil`.
    let onMoveToPage: (Int?) -> Void

    nonisolated static func == (lhs: FleetWorkspaceCard, rhs: FleetWorkspaceCard) -> Bool {
        lhs.workspace === rhs.workspace
            && lhs.isSelected == rhs.isSelected
            && lhs.appearance == rhs.appearance
            && lhs.size == rhs.size
            && lhs.dropEdge == rhs.dropEdge
            && lhs.isMultiSelected == rhs.isMultiSelected
            && lhs.isInGroup == rhs.isInGroup
            && lhs.multiSelectionCount == rhs.multiSelectionCount
            && lhs.pageCount == rhs.pageCount
            && lhs.pageIndex == rhs.pageIndex
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: FleetCanvasTheme.cardCornerRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            // The header sits on the terminal fill, so its text follows the
            // terminal theme rather than the system appearance.
            FleetWorkspaceCardHeader(
                workspace: workspace,
                isSelected: isSelected,
                colorScheme: colorScheme,
                isMultiSelected: isMultiSelected,
                isInGroup: isInGroup,
                multiSelectionCount: multiSelectionCount,
                pageCount: pageCount,
                pageIndex: pageIndex,
                onSelect: onSelect,
                onToggleMultiSelection: onToggleMultiSelection,
                onGroupSelection: onGroupSelection,
                onExitGroup: onExitGroup,
                onRenameCommit: onRenameCommit,
                onRequestClose: onRequestClose,
                onMoveToPage: onMoveToPage
            )
            .environment(\.colorScheme, colorScheme)
            Divider()
                .overlay(FleetCanvasTheme.cardHeaderDivider(colorScheme))
            WorkspaceContentView(
                workspace: workspace,
                isWorkspaceVisible: true,
                isWorkspaceInputActive: isSelected,
                rendersInactiveWorkspaceContent: true,
                onWorkspaceInputRequested: onSelect,
                rightSidebarOwnsInputFocus: false,
                isFullScreen: false,
                workspacePortalPriority: isSelected ? 2 : 0,
                windowAppearance: appearance,
                onThemeRefreshRequest: { _, _, _, _ in }
            )
        }
        .frame(width: size.width, height: size.height)
        .background(shape.fill(cardBackgroundColor))
        .clipShape(shape)
        .overlay {
            shape.stroke(
                isSelected ? FleetCanvasTheme.selectedCardBorder : FleetCanvasTheme.cardBorder(colorScheme),
                lineWidth: isSelected ? 2 : 1
            )
        }
        // Multi-selection reads as a dashed ring so it never looks like keyboard
        // focus, which the solid ring already means.
        .overlay {
            if isMultiSelected {
                shape.strokeBorder(
                    FleetCanvasTheme.accent,
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
            }
        }
        // Insertion preview: the edge the dragged card would take, which is also
        // the side the new group's divider will sit on.
        .overlay(alignment: dropEdge.map(Self.alignment(for:)) ?? .center) {
            if let dropEdge {
                Capsule()
                    .fill(FleetCanvasTheme.reorderIndicator)
                    .frame(
                        width: dropEdge.axis == .horizontal ? 3 : nil,
                        height: dropEdge.axis == .horizontal ? nil : 3
                    )
                    .padding(dropEdge.axis == .horizontal ? .vertical : .horizontal, 6)
            }
        }
        .shadow(color: FleetCanvasTheme.cardShadow(colorScheme), radius: 14, y: 7)
    }

    private var cardBackgroundColor: Color {
        Color(nsColor: appearance.terminalBackgroundColor)
            .opacity(FleetCanvasTheme.cardBackgroundOpacity)
    }

    private static func alignment(for edge: FleetCanvasLayoutEdge) -> Alignment {
        switch edge {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }

    /// Scheme readable against this card's terminal fill, which is what the
    /// header and border sit on.
    private var colorScheme: ColorScheme {
        appearance.chromeColorScheme
    }
}
