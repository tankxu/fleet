import AppKit
import CmuxAppKitSupportUI
import CmuxFoundation
import CmuxWorkspaces
import SwiftUI
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The board re-renders on every tab manager change, so these comparisons decide
/// how many cards a workspace switch has to re-evaluate.
@MainActor
@Suite("Fleet workspace card equality")
struct FleetWorkspaceCardEquatableTests {
    private func makeAppearance(backgroundHex: String = "#272822") -> WindowAppearanceSnapshot {
        let backgroundColor = NSColor(hex: backgroundHex) ?? .black
        return WindowAppearanceSnapshot(
            terminalBackgroundColor: backgroundColor,
            terminalBackgroundOpacity: 1,
            terminalBackgroundBlur: .disabled,
            terminalRenderingMode: .windowHostBackdrop,
            unifySurfaceBackdrops: true,
            sidebarSettings: SidebarBackdropSettingsSnapshot(
                materialRawValue: SidebarMaterialOption.sidebar.rawValue,
                blendModeRawValue: SidebarBlendModeOption.withinWindow.rawValue,
                stateRawValue: SidebarStateOption.followWindow.rawValue,
                tintHex: "#000000",
                tintHexLight: nil,
                tintHexDark: nil,
                tintOpacity: 0.18,
                cornerRadius: 0,
                blurOpacity: 1,
                colorScheme: .dark
            ),
            windowGlassSettings: WindowGlassSettingsSnapshot(
                sidebarBlendModeRawValue: SidebarBlendModeOption.withinWindow.rawValue,
                isEnabled: false,
                tintHex: "#000000",
                tintOpacity: 0.03
            )
        )
    }

    private func makeCard(
        workspace: Workspace,
        isSelected: Bool = false,
        appearance: WindowAppearanceSnapshot? = nil,
        size: CGSize = CGSize(width: 400, height: 300),
        pageCount: Int = 1,
        onSelect: @escaping () -> Void = {}
    ) -> FleetWorkspaceCard {
        FleetWorkspaceCard(
            workspace: workspace,
            isSelected: isSelected,
            appearance: appearance ?? makeAppearance(),
            size: size,
            dropEdge: nil,
            isMultiSelected: false,
            isInGroup: false,
            multiSelectionCount: 0,
            pageCount: pageCount,
            pageIndex: 0,
            onSelect: onSelect,
            onToggleMultiSelection: {},
            onGroupSelection: { _ in },
            onExitGroup: {},
            onRenameCommit: { _ in },
            onRequestClose: {},
            onMoveToPage: { _ in }
        )
    }

    @Test("Adding a page re-evaluates the card so Move to Page lists it")
    func pageCountChangeIsNotEqual() {
        let workspace = Workspace()

        #expect(makeCard(workspace: workspace, pageCount: 1) != makeCard(workspace: workspace, pageCount: 2))
    }

    @Test("Rebuilt closures alone do not re-evaluate a card")
    func rebuiltClosuresCompareEqual() {
        let workspace = Workspace()

        #expect(makeCard(workspace: workspace, onSelect: {}) == makeCard(workspace: workspace, onSelect: {}))
    }

    @Test("A selection change re-evaluates the card")
    func selectionChangeCompareUnequal() {
        let workspace = Workspace()

        #expect(makeCard(workspace: workspace, isSelected: false) != makeCard(workspace: workspace, isSelected: true))
    }

    @Test("A different workspace in the same slot re-evaluates the card")
    func differentWorkspaceComparesUnequal() {
        #expect(makeCard(workspace: Workspace()) != makeCard(workspace: Workspace()))
    }

    @Test("A resize re-evaluates the card")
    func sizeChangeComparesUnequal() {
        let workspace = Workspace()

        #expect(
            makeCard(workspace: workspace, size: CGSize(width: 400, height: 300))
                != makeCard(workspace: workspace, size: CGSize(width: 500, height: 300))
        )
    }

    @Test("A theme change re-evaluates the card")
    func appearanceChangeComparesUnequal() {
        let workspace = Workspace()

        #expect(
            makeCard(workspace: workspace, appearance: makeAppearance(backgroundHex: "#272822"))
                != makeCard(workspace: workspace, appearance: makeAppearance(backgroundHex: "#FFFFFF"))
        )
    }
}
