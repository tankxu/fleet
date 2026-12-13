import Foundation

/// The gatekeeper defaults (`src/config.js` `DEFAULTS`) for the fields the editor shows.
///
/// Used only to display the effective value of a field the file omits. The
/// editor writes a field back only when the user changed it, so these
/// defaults are never copied into `config.json`. Secret-file defaults are
/// intentionally absent: the gatekeeper's defaults point at the production
/// twin's files, and a new twin must name its own.
struct TwinConfigDefaults {
    static let values: [String: JSONValue] = [
        "gateway.enabled": .bool(true),
        "api.enabled": .bool(false),
        "api.port": .number(8787),
        "telegram.enabled": .bool(false),
        "telegram.mode": .string("polling"),
        "telegram.webhook.enabled": .bool(false),
        "telegram.webhook.port": .number(8788),
        "channels.levelup.fullText": .bool(true),
        "channels.api.fullText": .bool(true),
        "channels.telegram.fullText": .bool(false),
        "github.enabled": .bool(true),
        "research.ref": .string("main"),
        "vault.enabled": .bool(false),
        "sessions.mode": .string("headless"),
        "sessions.settingSources": .string("project,local"),
        "rate.maxConcurrentSessions": .number(2),
        "commands.review": .array([]),
        "commands.research": .array([]),
        "commands.vault": .string("*"),
        "commands.status": .string("*"),
        "commands.cancel": .string("initiator"),
        "commands.supplement": .string("initiator"),
    ]
}
