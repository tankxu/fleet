import Foundation

/// `cli.js check-config`: `{ok, errors[], warnings[]}`.
public struct TwinCheckResult: Sendable, Equatable {
    /// Whether the gatekeeper would accept the config.
    public var ok: Bool
    /// Blocking problems.
    public var errors: [String]
    /// Non-blocking problems.
    public var warnings: [String]

    /// Creates a result.
    public init(ok: Bool, errors: [String], warnings: [String]) {
        self.ok = ok
        self.errors = errors
        self.warnings = warnings
    }

    init(json: JSONValue) {
        let errors = json["errors"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let single = json["error"]?.stringValue.map { [$0] } ?? []
        self.init(
            ok: json["ok"]?.boolValue == true && errors.isEmpty,
            errors: errors.isEmpty ? single : errors,
            warnings: json["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
    }
}

/// A token freshly issued by `api-token.mjs`; the plaintext exists only here, once.
public struct TwinIssuedToken: Sendable, Equatable {
    /// Token name.
    public var name: String
    /// Identity, `api:<name>`.
    public var identity: String
    /// The plaintext token.
    public var token: TwinSecret
}

/// One row of `api-token.mjs --list`.
public struct TwinAPITokenInfo: Sendable, Equatable, Identifiable, Hashable {
    /// Token name.
    public var name: String
    /// Identity, `api:<name>`.
    public var identity: String
    public var id: String { name }

    /// Creates a row.
    public init(name: String, identity: String) {
        self.name = name
        self.identity = identity
    }
}

/// `slot.mjs unisolate`'s outcome.
public enum TwinUnisolateOutcome: Sendable, Equatable {
    /// The marker was removed (or there was none).
    case released(wasIsolated: Bool)
    /// Claude processes for the slot's session are still alive.
    case processesRemain(pids: [Int])
    /// The script could not confirm the slot is clean (reason code such as `no_session_id`, `ps_failed`).
    case cannotConfirm(reason: String)
    /// An active task still owns the slot.
    case slotBusy(task: Int?)
    /// Any other refusal (error code).
    case failed(String)
}

/// `launchd.mjs` output.
public struct TwinLaunchdState: Sendable, Equatable {
    /// Whether the plist file exists.
    public var plistExists: Bool
    /// Whether launchd has the label loaded.
    public var loaded: Bool
    /// Whether the job is running.
    public var running: Bool
    /// launchd's state word.
    public var state: String?
    /// The job's pid.
    public var pid: Int?

    /// Creates a state.
    public init(plistExists: Bool, loaded: Bool, running: Bool, state: String?, pid: Int?) {
        self.plistExists = plistExists
        self.loaded = loaded
        self.running = running
        self.state = state
        self.pid = pid
    }

    init(json: JSONValue) {
        self.init(
            plistExists: json["plist_exists"]?.boolValue ?? false,
            loaded: json["loaded"]?.boolValue ?? false,
            running: json["running"]?.boolValue ?? false,
            state: json["state"]?.stringValue,
            pid: json["pid"]?.intValue
        )
    }
}

/// `launchd.mjs install` outcome.
public enum TwinLaunchdInstallOutcome: Sendable, Equatable {
    /// The plist is in place (`changed` false when identical).
    case installed(changed: Bool)
    /// A different plist exists; `diff` lines (`- old` / `+ new`) need confirmation, then install with `replace`.
    case existsDifferent(diff: [String])
}

/// A script ran but reported failure.
public struct TwinScriptFailure: Error, Sendable, Equatable, CustomStringConvertible {
    /// Script file name, e.g. `secret.mjs`.
    public var script: String
    /// The `error` code from the JSON, or a summary.
    public var code: String
    /// The exit status. 3 means the gatekeeper's own integrity check refused its code directory.
    public var exitCode: Int32
    /// Problem lines the script reported (`code_dir_unsafe`, `config_dir_unsafe`, `node_unsafe`).
    public var problems: [String]

    /// Creates a failure.
    public init(script: String, code: String, exitCode: Int32, problems: [String] = []) {
        self.script = script
        self.code = code
        self.exitCode = exitCode
        self.problems = problems
    }

    /// Whether the script refused because its code, config directory or node is unsafe.
    public var isIntegrityRefusal: Bool {
        exitCode == 3 || ["code_dir_unsafe", "config_dir_unsafe", "node_unsafe"].contains(code)
    }

    public var description: String { "\(script): \(code) (exit \(exitCode))" }
}
