import CmuxChief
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
    /// How Chief's own commands get approved: a ``ChiefPermissionMode`` raw value
    /// (`approve`, `auto` or `bypass`).
    static let permissionModeKey = "chief.permissionMode"
    /// The pre-0.1.5 switch "run all of Chief's commands without asking";
    /// read once and migrated into ``permissionModeKey`` as `bypass`.
    static let legacyBypassPermissionsKey = "chief.bypassPermissions"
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
        migrateLegacyBypass(defaults)
        defaults.register(defaults: [
            harnessKey: "claude",
            modelKey: "",
            effortKey: "",
            permissionModeKey: ChiefPermissionMode.default.rawValue,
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
    static var permissionMode: ChiefPermissionMode {
        ChiefPermissionMode(lenient: UserDefaults.standard.string(forKey: permissionModeKey))
    }

    /// Turns the old boolean into a stored mode once, then drops it. A user
    /// who had the bypass on keeps it; everyone else lands on the default.
    static func migrateLegacyBypass(_ defaults: UserDefaults) {
        guard defaults.object(forKey: legacyBypassPermissionsKey) != nil else { return }
        let stored = defaults.object(forKey: permissionModeKey) as? String
        let mode = ChiefPermissionMode.migrated(stored: stored, legacyBypass: defaults.bool(forKey: legacyBypassPermissionsKey))
        defaults.set(mode.rawValue, forKey: permissionModeKey)
        defaults.removeObject(forKey: legacyBypassPermissionsKey)
    }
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
