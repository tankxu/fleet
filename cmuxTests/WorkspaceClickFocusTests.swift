import Foundation
import AppKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Clicking a pane of a workspace that isn't selected (a fleet-canvas card) must
/// leave focus on that pane once the selection has settled, not on the pane the
/// workspace had when it was last left.
@MainActor
@Suite(.serialized)
struct WorkspaceClickFocusTests {
    @Test func clickedPaneSurvivesTheSelectionRestore() async throws {
        let manager = TabManager()
        let first = manager.addWorkspace(select: true, autoWelcomeIfNeeded: false)
        let second = manager.addWorkspace(select: true, autoWelcomeIfNeeded: false)
        let left = try #require(second.focusedPanelId)
        let right = try #require(second.newTerminalSplit(from: left, orientation: .horizontal))
        second.focusPanel(left)
        try await settle()

        // Leaving the workspace remembers `left` as where it was.
        manager.selectWorkspace(first)
        try await settle()

        second.focusPanelForPendingSelection(right.id)
        manager.selectWorkspace(second)
        try await settle()

        #expect(manager.selectedTabId == second.id)
        #expect(second.focusedPanelId == right.id)
    }

    @Test func anUnknownPanelChangesNothing() throws {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: true, autoWelcomeIfNeeded: false)
        let focused = try #require(workspace.focusedPanelId)
        workspace.focusPanelForPendingSelection(UUID())
        #expect(workspace.focusedPanelId == focused)
    }

    /// Selection applies its focus in a main-queue block after it changes. A nested
    /// run loop inside this test's own main-queue turn wouldn't run that block: give
    /// the main actor up instead.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }
}
