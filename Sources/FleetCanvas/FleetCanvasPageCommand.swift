import Foundation

/// A page operation asked for from outside the board: a shortcut, or the New
/// Workspace menu. The board owns the pages, so these are posted to it rather
/// than applied here; the page bar's own buttons run the same board methods.
enum FleetCanvasPageCommand: Equatable {
    /// 1-based, with 9 meaning the last page, like the numbered workspace shortcuts.
    case select(number: Int)
    case newPage
    /// Shows the page holding a workspace that was explicitly asked for, even
    /// when it was already the selected workspace (so selection did not change).
    case reveal(workspaceId: UUID)

    private static let userInfoKey = "command"

    /// Asks the board showing `tabManager` to run `command`. Returns false when
    /// the window is not showing the board, so a caller can let the key through.
    @MainActor
    @discardableResult
    static func post(_ command: FleetCanvasPageCommand, to tabManager: TabManager) -> Bool {
        guard UserDefaults.standard.bool(forKey: FleetCanvasSettings.enabledKey) else { return false }
        NotificationCenter.default.post(
            name: .fleetCanvasPageCommand,
            object: tabManager,
            userInfo: [userInfoKey: command]
        )
        return true
    }

    static func command(from notification: Notification) -> FleetCanvasPageCommand? {
        notification.userInfo?[userInfoKey] as? FleetCanvasPageCommand
    }

    /// Index of the page `number` selects among `pageCount` pages, if any.
    static func pageIndex(forNumber number: Int, pageCount: Int) -> Int? {
        guard (1...9).contains(number), pageCount > 0 else { return nil }
        let index = number == 9 ? pageCount - 1 : number - 1
        return index < pageCount ? index : nil
    }
}

extension Notification.Name {
    static let fleetCanvasPageCommand = Notification.Name("FleetCanvasPageCommand")
}
