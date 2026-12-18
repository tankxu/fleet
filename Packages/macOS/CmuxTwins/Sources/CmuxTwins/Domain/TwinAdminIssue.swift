import Foundation

/// Something that went wrong, for the UI to describe in the user's language.
///
/// Carries codes and paths only; never secret values.
public enum TwinAdminIssue: Error, Sendable, Equatable {
    /// A work-twin script reported failure.
    case script(TwinScriptFailure)
    /// The loopback API failed.
    case api(TwinAPIError)
    /// The keychain failed.
    case keychain(OSStatus)
    /// The registry could not be read or written.
    case registry(TwinRegistryError)
    /// `check-config` rejected the config; nothing was written.
    case configRejected([String])
    /// A process could not be launched.
    case process(TwinProcessError)
    /// The twin's fields are invalid.
    case invalidEntry([TwinValidationIssue])
    /// `config.json` is not owned by the current user (the gatekeeper refuses to load it).
    case configNotOwned(String)
    /// The code directory, a script or node can be modified by someone else; nothing ran.
    case codeUntrusted([TwinPathProblem])
    /// The runtime directory is not an empty directory of the user's own.
    case runtimeDir(TwinRuntimeDirectory.Problem)
    /// Anything else (file I/O), as a short description without secrets.
    case other(String)

    /// Classifies any thrown error.
    public init(_ error: any Error) {
        switch error {
        case let issue as TwinAdminIssue: self = issue
        case let failure as TwinScriptFailure: self = .script(failure)
        case let api as TwinAPIError: self = .api(api)
        case let keychain as TwinKeychainError: self = .keychain(keychain.status)
        case let registry as TwinRegistryError: self = .registry(registry)
        case let process as TwinProcessError: self = .process(process)
        case let file as SecureFileError: self = .other(file.description)
        case let trust as TwinCodeTrustFailure: self = .codeUntrusted(trust.problems)
        case let dir as TwinRuntimeDirectory.Problem: self = .runtimeDir(dir)
        default: self = .other(String(describing: type(of: error)) + ": " + (error as NSError).localizedDescription)
        }
    }
}
