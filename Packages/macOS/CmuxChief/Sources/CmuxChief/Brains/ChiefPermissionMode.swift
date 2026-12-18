public import Foundation

/// How Chief's own tool calls get approved.
///
/// Stored in Chief settings (``rawValue``), handed to the harness when a
/// brain starts, and described to the model in the system prompt.
///
/// ```swift
/// ChiefPermissionMode(lenient: "auto").claudePermissionMode   // "auto"
/// ChiefPermissionMode.migrated(stored: nil, legacyBypass: true) // .bypass
/// ```
public enum ChiefPermissionMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Every call outside ``ChiefToolPolicy``'s allow list shows an approval card.
    case approve
    /// Claude Code's classifier approves safe calls on its own; whatever it
    /// does not approve still shows an approval card. The default.
    case auto
    /// No approval cards: the harness runs everything.
    case bypass

    public var id: String { rawValue }

    /// The mode new installs start with.
    public static let `default`: ChiefPermissionMode = .auto

    /// Parses a stored value; unknown or empty values fall back to the default.
    public init(lenient raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch trimmed {
        case "approve", "ask", "default", "manual": self = .approve
        case "auto": self = .auto
        case "bypass", "bypasspermissions", "dangerously-skip-permissions": self = .bypass
        default: self = .default
        }
    }

    /// The mode for a settings store that may predate this enum.
    ///
    /// - Parameters:
    ///   - stored: The value under the mode key, nil when never written.
    ///   - legacyBypass: The old boolean "run all of Chief's commands without asking".
    /// - Returns: `stored` when present; otherwise ``bypass`` when the old
    ///   switch was on, else the default.
    public static func migrated(stored: String?, legacyBypass: Bool) -> ChiefPermissionMode {
        if let stored, !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ChiefPermissionMode(lenient: stored)
        }
        return legacyBypass ? .bypass : .default
    }

    /// The value for Claude Code's `--permission-mode`.
    public var claudePermissionMode: String {
        switch self {
        case .approve: return "default"
        case .auto: return "auto"
        case .bypass: return "bypassPermissions"
        }
    }

    /// Codex's `approvalPolicy` for `thread/start`: `untrusted` asks before
    /// anything not known safe, `on-request` lets the model ask only when it
    /// needs to leave the sandbox (Codex's nearest match to auto mode), and
    /// `never` asks nothing.
    public var codexApprovalPolicy: String {
        switch self {
        case .approve: return "untrusted"
        case .auto: return "on-request"
        case .bypass: return "never"
        }
    }

    /// Codex's `sandbox` for `thread/start`: writes stay inside the working
    /// directory unless the user chose bypass.
    public var codexSandbox: String {
        switch self {
        case .approve, .auto: return "workspace-write"
        case .bypass: return "danger-full-access"
        }
    }

    /// Whether the harness runs without any approval cards.
    public var skipsApprovals: Bool { self == .bypass }
}
