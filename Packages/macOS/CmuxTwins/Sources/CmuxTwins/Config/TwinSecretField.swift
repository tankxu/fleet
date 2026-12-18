import Foundation

/// A config field that names a secret file. The app only sets, replaces or
/// revokes these files; it never reads them.
public enum TwinSecretField: String, CaseIterable, Sendable, Identifiable {
    /// LevelUp bot token.
    case levelupToken = "gateway.tokenFile"
    /// Telegram bot token.
    case telegramToken = "telegram.tokenFile"
    /// Telegram webhook secret.
    case telegramWebhookSecret = "telegram.webhook.secretTokenFile"
    /// GitHub read-only PAT.
    case githubReadToken = "github.readTokenFile"
    /// GitHub comment PAT.
    case githubCommentToken = "github.patFile"
    /// Vault SSH key.
    case vaultSSHKey = "vault.sshKey"

    public var id: String { rawValue }

    /// The dotted config path.
    public var configPath: String { rawValue }

    /// The default file name under a twin's secret directory.
    public var defaultFileName: String {
        switch self {
        case .levelupToken: return "bot-token"
        case .telegramToken: return "telegram-bot-token"
        case .telegramWebhookSecret: return "telegram-webhook-secret"
        case .githubReadToken: return "github-read-token"
        case .githubCommentToken: return "github-pat"
        case .vaultSSHKey: return "refill_ed25519"
        }
    }

    /// The config switches revoking this secret turns off (path → value).
    public var revocationChanges: [(String, JSONValue)] {
        switch self {
        case .levelupToken: return [("gateway.enabled", .bool(false))]
        case .telegramToken: return [("telegram.enabled", .bool(false))]
        case .telegramWebhookSecret: return [("telegram.mode", .string("polling")), ("telegram.webhook.enabled", .bool(false))]
        case .githubReadToken, .githubCommentToken: return [("github.enabled", .bool(false))]
        case .vaultSSHKey: return [("vault.enabled", .bool(false))]
        }
    }
}
