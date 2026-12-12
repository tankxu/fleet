import CMUXAuthCore
import CmuxAuthRuntime
import Foundation

/// Fleet's account-free ``AuthClient``: the app is always "signed in" as this
/// device, with no server behind it.
///
/// Fleet authorizes every Mac connection with a per-Mac device-pairing
/// credential (see `CmxDevicePairingCredential`), so there is no account to
/// sign in to. Plugging this client into ``AuthCoordinator`` keeps the shell's
/// existing "authenticated" gates satisfied without contacting Stack Auth or
/// cmux. The token it reports is an inert placeholder: no Fleet code path
/// sends it to a Mac, and every cmux API origin is disabled at build time.
struct LocalDeviceAuthClient: AuthClient {
    /// The inert placeholder token. Never a credential anywhere.
    static let placeholderToken = "fleet-local-device"

    /// The local identity the shell keys per-user state (paired Macs, caches) by.
    static let localUser = CMUXAuthUser(
        id: "fleet-local-device",
        primaryEmail: nil,
        displayName: nil,
        profileImageURL: nil
    )

    func accessToken() async -> String? { Self.placeholderToken }
    func refreshToken() async -> String? { Self.placeholderToken }
    func forceRefreshAccessToken() async -> String? { Self.placeholderToken }
    func currentUser(throwOnMissing: Bool) async throws -> CMUXAuthUser? { Self.localUser }
    func listTeams() async throws -> [CMUXAuthTeam] { [] }

    func sendMagicLinkEmail(email: String, callbackURL: String) async throws -> String {
        throw AuthError.unauthorized
    }

    func signInWithMagicLink(code: String) async throws {}
    func signInWithCredential(email: String, password: String) async throws {}
    func signInWithOAuth(provider: String, anchor: any AuthPresentationAnchoring) async throws {}
    func storedAccessToken() async -> String? { Self.placeholderToken }
    func clearLocalSession() async {}
    func clearLocalSession(ifRefreshTokenMatches refreshToken: String) async {}
    func revokeSession(accessToken: String?, refreshToken: String?) async throws {}

    func freshAccessToken(accessToken: String?, refreshToken: String) async -> String? {
        Self.placeholderToken
    }
}
