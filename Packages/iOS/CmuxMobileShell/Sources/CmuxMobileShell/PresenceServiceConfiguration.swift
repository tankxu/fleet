public import Foundation

/// Service-resolution members: which presence service (the `workers/presence`
/// Cloudflare Worker) this app talks to. Mirrors the Mac's `PresenceSettings`
/// resolution: an env override wins (dev/tagged builds), then the defaults
/// key, then the baked Info.plist value. Fleet runs no presence worker of its
/// own and must never fall back to cmux's, so with none of those set presence
/// is off.
extension PresenceClient {
    /// Env override, mirroring the Mac's `CMUX_PRESENCE_BASE_URL`.
    public static let serviceURLEnvKey = "CMUX_PRESENCE_BASE_URL"
    /// UserDefaults override, mirroring the Mac's `presenceServiceURL`.
    public static let serviceURLDefaultsKey = "presenceServiceURL"
    /// Info.plist override key. A tapped iOS device app sees no shell env, so the
    /// reload scripts BAKE this into the tagged build's Info.plist (from
    /// `CMUX_PRESENCE_BASE_URL`) to point the build at a per-developer isolated
    /// worker (see workers/presence/scripts/deploy-dev.sh). This is how several
    /// people dogfood the presence/backup worker at once without sharing one
    /// instance.
    public static let serviceURLInfoPlistKey = "CMUXPresenceBaseURL"
    /// The presence service base URL for this process, or `nil` (presence off)
    /// when no override is set. Precedence: env, then UserDefaults, then the
    /// baked Info.plist value.
    public static func resolvedServiceBaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        infoPlistValue: String? = Bundle.main.object(forInfoDictionaryKey: serviceURLInfoPlistKey) as? String
    ) -> String? {
        let override = environment[serviceURLEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? defaults.string(forKey: serviceURLDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? infoPlistValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let override, !override.isEmpty else { return nil }
        return override
    }
}
