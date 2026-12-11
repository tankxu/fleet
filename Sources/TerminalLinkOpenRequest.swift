import Foundation

/// Immutable context captured when Ghostty asks cmux to open a terminal link.
struct TerminalLinkOpenRequest: Sendable {
    let rawValue: String
    let sourceWorkspaceId: UUID?
    let sourcePanelId: UUID?
    let workingDirectory: String?
    /// The link was clicked with Command-Option: open it in the system default
    /// browser even when terminal links normally open in Fleet's browser.
    var opensInDefaultBrowser = false
}
