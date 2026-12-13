import Foundation

/// The minimal environment every work-twin script gets, built from scratch.
///
/// Nothing is inherited from Fleet: no `SSH_AUTH_SOCK`, no `GH_*`, no
/// `CMUX_*`, no tokens, and in particular no `WORK_TWIN_TEST` (which unlocks
/// test-only script options). Only `PATH=/usr/bin:/bin`, `HOME`, `USER` and
/// `LANG`. Node scripts are started with the twin's absolute node path, so
/// they need nothing on `PATH`.
public struct TwinScriptEnvironment: Sendable, Equatable {
    /// The system `PATH`.
    public static let systemPath = "/usr/bin:/bin"

    /// The variables.
    public let variables: [String: String]

    /// Builds the environment.
    ///
    /// - Parameters:
    ///   - home: `HOME`.
    ///   - user: `USER`.
    public init(home: String, user: String) {
        variables = [
            "PATH": Self.systemPath,
            "HOME": home,
            "USER": user,
            "LANG": "en_US.UTF-8",
        ]
    }

    /// The environment for the current user.
    public static func current() -> TwinScriptEnvironment {
        TwinScriptEnvironment(home: NSHomeDirectory(), user: NSUserName())
    }

    /// The same variables with `directory` put in front of `PATH`.
    ///
    /// Only for `install-profiles.sh`, which runs `node` by name; `directory` is the
    /// twin's registered absolute node directory.
    public func prependingPath(_ directory: String) -> [String: String] {
        var copy = variables
        copy["PATH"] = directory + ":" + Self.systemPath
        return copy
    }
}
