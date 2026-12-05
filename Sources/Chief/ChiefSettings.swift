import Foundation

/// Defaults keys and values for Fleet's Chief. Edited from the gear menu in
/// the Chief window; read directly from `UserDefaults` everywhere else.
enum ChiefSettings {
    /// `claude` or `codex`: the CLI Chief itself runs on.
    static let harnessKey = "chief.harness"
    /// The model id; empty uses the harness default.
    static let modelKey = "chief.model"
    /// The effort level; empty uses the model default.
    static let effortKey = "chief.effort"
    /// Chief's own commands run without approval cards.
    static let bypassPermissionsKey = "chief.bypassPermissions"
    /// The window moves off the terminal the user is working in.
    static let autoAvoidKey = "chief.autoAvoid"
    /// ⌥⇧Space shows and hides Chief from any app.
    static let globalHotkeyKey = "chief.globalHotkey"
    /// Folders whose subfolders are projects, one per line.
    static let projectRootsKey = "chief.projectRoots"
    /// Chief writes a short reply when an agent it started finishes or needs input.
    static let autoBriefKey = "chief.autoBrief"
    /// Agents in every workspace (not only those Chief started or resumed)
    /// report finishing or needing input to Chief's chat.
    static let reportAllWorkspacesKey = "chief.reportAllWorkspaces"
    /// The window's last frame, as `NSStringFromRect`.
    static let frameKey = "chief.panelFrame"
    /// Whether the window was open when the app quit.
    static let wasOpenKey = "chief.wasOpen"
    /// The window stays in front of everything: other apps, every Space,
    /// full-screen apps, and Fleet itself hidden or deactivated.
    static let pinnedKey = "chief.pinned"

    static let defaultProjectRoots = "~/LocalDev"

    static func registerDefaults(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            harnessKey: "claude",
            modelKey: "",
            effortKey: "",
            bypassPermissionsKey: false,
            autoAvoidKey: true,
            globalHotkeyKey: true,
            projectRootsKey: defaultProjectRoots,
            autoBriefKey: true,
            pinnedKey: false,
            reportAllWorkspacesKey: true,
        ])
    }

    static var harness: String { UserDefaults.standard.string(forKey: harnessKey) ?? "claude" }
    static var model: String { UserDefaults.standard.string(forKey: modelKey) ?? "" }
    static var effort: String { UserDefaults.standard.string(forKey: effortKey) ?? "" }
    static var bypassPermissions: Bool { UserDefaults.standard.bool(forKey: bypassPermissionsKey) }
    static var autoAvoid: Bool { UserDefaults.standard.bool(forKey: autoAvoidKey) }
    static var globalHotkey: Bool { UserDefaults.standard.bool(forKey: globalHotkeyKey) }
    static var autoBrief: Bool { UserDefaults.standard.bool(forKey: autoBriefKey) }
    static var pinned: Bool { UserDefaults.standard.bool(forKey: pinnedKey) }
    static var reportAllWorkspaces: Bool { UserDefaults.standard.bool(forKey: reportAllWorkspacesKey) }

    /// The project roots as absolute, standardized paths.
    static var projectRoots: [String] {
        let raw = UserDefaults.standard.string(forKey: projectRootsKey) ?? defaultProjectRoots
        return parseRoots(raw)
    }

    static func parseRoots(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath }
            .filter { !$0.isEmpty }
            .map { ($0 as NSString).standardizingPath }
    }
}
