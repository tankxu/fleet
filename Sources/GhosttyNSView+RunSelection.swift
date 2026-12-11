import AppKit
import GhosttyKit

extension GhosttyNSView {
    /// Adds "Run" for a non-blank selection: runs the selected text in a new
    /// terminal split beside this one (see ``TabManager/runSelectionInNewSplit(tabId:surfaceId:selection:)``).
    func addRunSelectionMenuItem(to menu: NSMenu, surface: ghostty_surface_t) {
        guard terminalSurface != nil,
              let selection = readSelectionSnapshot(surface: surface)?.string,
              RunSelectionSplitPlacement().shellInput(forSelection: selection) != nil else { return }
        let item = menu.addItem(
            withTitle: String(localized: "terminalContextMenu.runSelection", defaultValue: "Run"),
            action: #selector(runCurrentSelection(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.image = NSImage(systemSymbolName: "play", accessibilityDescription: nil)
    }

    @objc func runCurrentSelection(_ sender: Any?) {
        guard let selection = readSelectionSnapshot()?.string,
              let surfaceId = terminalSurface?.id,
              let tabId,
              let app = AppDelegate.shared,
              let manager = app.tabManagerFor(tabId: tabId) ?? app.tabManager,
              manager.runSelectionInNewSplit(tabId: tabId, surfaceId: surfaceId, selection: selection) else {
            NSSound.beep()
            return
        }
    }
}
