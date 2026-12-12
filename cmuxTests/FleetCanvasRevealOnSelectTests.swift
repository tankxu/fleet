import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// `fleet chief show`, `workspace.select` and the other show paths go through
/// `TabManager.selectWorkspace`. The board follows selection changes on its
/// own, so the case that broke was showing the workspace that was already
/// selected while the board displayed another page: nothing changed, and the
/// page never switched.
@MainActor
@Suite("Fleet canvas reveals the page of a shown workspace", .serialized)
struct FleetCanvasRevealOnSelectTests {
    private func revealedWorkspaceIds(on manager: TabManager, during action: () -> Void) -> [UUID] {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: FleetCanvasSettings.enabledKey)
        defaults.set(true, forKey: FleetCanvasSettings.enabledKey)
        defer { defaults.set(previous, forKey: FleetCanvasSettings.enabledKey) }

        var revealed: [UUID] = []
        let token = NotificationCenter.default.addObserver(
            forName: .fleetCanvasPageCommand, object: manager, queue: nil
        ) { notification in
            if case .reveal(let workspaceId) = FleetCanvasPageCommand.command(from: notification) {
                revealed.append(workspaceId)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        action()
        return revealed
    }

    @Test("Showing the already-selected workspace still asks the board for its page")
    func alreadySelectedWorkspaceIsRevealed() throws {
        let manager = TabManager()
        let workspace = try #require(manager.selectedWorkspace)
        let revealed = revealedWorkspaceIds(on: manager) { manager.selectWorkspace(workspace) }
        #expect(revealed == [workspace.id])
    }

    @Test("Showing another workspace asks for its page too")
    func otherWorkspaceIsRevealed() throws {
        let manager = TabManager()
        let other = manager.addWorkspace(title: "Other", select: false)
        let revealed = revealedWorkspaceIds(on: manager) { manager.selectWorkspace(other) }
        #expect(revealed == [other.id])
        #expect(manager.selectedTabId == other.id)
    }
}
