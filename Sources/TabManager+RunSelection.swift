import Foundation

extension TabManager {
    /// Runs `selection` in a new terminal split beside `surfaceId`, placed by
    /// the workspace's aspect ratio (see ``RunSelectionSplitPlacement``).
    ///
    /// The single action path for "Run" so any future entrypoint (shortcut,
    /// command palette) behaves identically to the context menu.
    /// - Returns: Whether a terminal was created and the input sent or queued.
    @discardableResult
    func runSelectionInNewSplit(tabId: UUID, surfaceId: UUID, selection: String) -> Bool {
        let placement = RunSelectionSplitPlacement()
        guard let shellInput = placement.shellInput(forSelection: selection),
              let tab = tabs.first(where: { $0.id == tabId }),
              tab.panels[surfaceId] != nil else { return false }
        let frame = tab.bonsplitController.layoutSnapshot().containerFrame
        let direction = placement.direction(workspaceWidth: frame.width, workspaceHeight: frame.height)
        guard let newPanelId = createSplit(tabId: tabId, surfaceId: surfaceId, direction: direction),
              let terminal = tab.panels[newPanelId] as? TerminalPanel else { return false }
        // Queued until the new shell is ready, so nothing is lost to startup.
        return terminal.sendInputResult(shellInput).accepted
    }
}
