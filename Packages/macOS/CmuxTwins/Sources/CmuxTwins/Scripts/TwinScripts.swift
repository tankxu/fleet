import Foundation

/// The work-twin scripts, run as the user with an absolute node, an argument
/// vector (never a shell string) and a minimal environment.
///
/// Every write the app makes to a twin goes through here or through
/// ``SecureFileWriter``; the loopback API is read-only. Secrets are passed to
/// `secret.mjs` on stdin only. The stdout of `api-token.mjs` (which carries the
/// one-time plaintext) is parsed and never logged.
///
/// ```swift
/// let scripts = TwinScripts(entry: entry, runner: TwinProcessRunner(), logger: TwinOSLogger())
/// let check = try await scripts.checkConfig(at: tempURL.path)
/// ```
public struct TwinScripts: Sendable {
    /// The twin.
    public let entry: TwinRegistryEntry
    private let runner: any TwinProcessRunning
    private let logger: any TwinAdminLogging
    private let environment: TwinScriptEnvironment
    private let trust: any TwinCodeTrustChecking

    /// Creates the script runner for one twin.
    ///
    /// - Parameters:
    ///   - entry: The twin (paths must be valid).
    ///   - runner: Spawns processes; tests inject a recorder.
    ///   - logger: Receives event names and argv, never secrets.
    ///   - environment: The child environment; defaults to ``TwinScriptEnvironment/current()``.
    ///   - trust: Checked before every run; a script whose code, directories or node
    ///     someone else could modify is never started.
    public init(entry: TwinRegistryEntry, runner: any TwinProcessRunning, logger: any TwinAdminLogging,
                environment: TwinScriptEnvironment? = nil, trust: any TwinCodeTrustChecking = TwinCodeTrustCheck()) {
        self.entry = entry
        self.runner = runner
        self.logger = logger
        self.environment = environment ?? .current()
        self.trust = trust
    }

    /// Problems with the twin's code directory and node (empty = trusted). Shown on the overview.
    public func codeTrustProblems() -> [TwinPathProblem] {
        trust.problems(codeDir: codeDir, script: nil, nodeBin: entry.nodeBin)
    }

    private func requireTrusted(script: String) throws {
        let problems = trust.problems(codeDir: codeDir, script: script, nodeBin: entry.nodeBin)
        guard problems.isEmpty else {
            logger.log("twin.code_untrusted", "\(entry.id) \(problems.count) problem(s); not running \(script)")
            throw TwinCodeTrustFailure(problems: problems)
        }
    }

    private var codeDir: String { entry.codeDir }

    // MARK: cli.js

    /// `node src/cli.js check-config <path>`.
    public func checkConfig(at path: String) async throws -> TwinCheckResult {
        let (json, _) = try await node("src/cli.js", ["check-config", path], acceptFailureJSON: true)
        return TwinCheckResult(json: json)
    }

    /// `node src/cli.js status <runtimeDir>`: slots and recent tasks when the gatekeeper is stopped.
    public func offlineStatus() async throws -> TwinOfflineStatus {
        let (json, _) = try await node("src/cli.js", ["status", entry.runtimeDir])
        return TwinOfflineStatus(json: json)
    }

    // MARK: api-token.mjs

    /// Issues (or rotates) the token `name`; the plaintext is returned once and never logged.
    public func createToken(name: String, tokenFile: String) async throws -> TwinIssuedToken {
        try Self.requireTokenName(name)
        try Self.requireAbsolute(tokenFile, script: "api-token.mjs")
        let (json, _) = try await node("scripts/api-token.mjs", [name, tokenFile, "--json"], logStdout: false)
        guard let token = json["token"]?.stringValue, !token.isEmpty else {
            throw TwinScriptFailure(script: "api-token.mjs", code: "no_token_in_output", exitCode: 0)
        }
        return TwinIssuedToken(name: json["name"]?.stringValue ?? name, identity: json["identity"]?.stringValue ?? "api:\(name)", token: TwinSecret(token))
    }

    /// Lists token names and identities (no hashes).
    public func listTokens(tokenFile: String) async throws -> [TwinAPITokenInfo] {
        try Self.requireAbsolute(tokenFile, script: "api-token.mjs")
        let (json, _) = try await node("scripts/api-token.mjs", ["--list", tokenFile, "--json"])
        return (json.arrayValue ?? []).compactMap { row in
            guard let name = row["name"]?.stringValue else { return nil }
            return TwinAPITokenInfo(name: name, identity: row["identity"]?.stringValue ?? "api:\(name)")
        }
    }

    /// Revokes the token `name`; returns whether one existed.
    @discardableResult
    public func revokeToken(name: String, tokenFile: String) async throws -> Bool {
        try Self.requireTokenName(name)
        try Self.requireAbsolute(tokenFile, script: "api-token.mjs")
        let (json, _) = try await node("scripts/api-token.mjs", ["--revoke", name, tokenFile, "--json"])
        return json["revoked"]?.boolValue ?? false
    }

    // MARK: secret.mjs

    /// Writes a secret file (600, atomic) with the value on stdin; the value never appears in argv.
    ///
    /// - Parameters:
    ///   - secret: The value.
    ///   - path: The secret file; must be the path one of `config`'s secret fields points at.
    ///   - config: The config file naming `path` (`secret.mjs` refuses any other target).
    public func setSecret(_ secret: TwinSecret, at path: String, config: String) async throws -> TwinSecretFileStatus {
        try Self.requireAbsolute(path, script: "secret.mjs")
        try Self.requireAbsolute(config, script: "secret.mjs")
        guard !secret.isBlank else { throw TwinScriptFailure(script: "secret.mjs", code: "empty_secret", exitCode: 0) }
        var input = secret.utf8Data()
        defer { input.resetBytes(in: 0..<input.count) }
        let (json, _) = try await node("scripts/secret.mjs", ["set", path, "--config", config], stdin: input)
        return TwinSecretFileStatus(json: json) ?? .probe(path: path)
    }

    /// Deletes a secret file that one of `config`'s secret fields points at.
    public func clearSecret(at path: String, config: String) async throws -> TwinSecretFileStatus {
        try Self.requireAbsolute(path, script: "secret.mjs")
        try Self.requireAbsolute(config, script: "secret.mjs")
        let (json, _) = try await node("scripts/secret.mjs", ["clear", path, "--config", config])
        return TwinSecretFileStatus(json: json) ?? .probe(path: path)
    }

    // MARK: slot.mjs

    /// Lifts a slot's isolation after the script confirms no leftover claude process.
    public func unisolate(profile: String, slot: Int) async throws -> TwinUnisolateOutcome {
        guard ["pr-review", "research"].contains(profile), (1...9).contains(slot) else { return .failed("bad_slot") }
        let (json, exit) = try await node("scripts/slot.mjs", ["unisolate", entry.runtimeDir, profile, String(slot), "--json"], acceptFailureJSON: true)
        if exit == 0, json["ok"]?.boolValue == true { return .released(wasIsolated: json["was_isolated"]?.boolValue ?? false) }
        switch json["error"]?.stringValue ?? "unknown" {
        case "processes_remain": return .processesRemain(pids: json["pids"]?.arrayValue?.compactMap(\.intValue) ?? [])
        case "cannot_confirm": return .cannotConfirm(reason: json["reason"]?.stringValue ?? "unknown")
        case "slot_busy": return .slotBusy(task: json["task"]?.intValue)
        case let other: return .failed(other)
        }
    }

    // MARK: launchd.mjs

    /// `launchd.mjs status`.
    public func launchdStatus() async throws -> TwinLaunchdState {
        let (json, _) = try await node("scripts/launchd.mjs", ["status", "--label", entry.launchdLabel, "--json"])
        return TwinLaunchdState(json: json)
    }

    /// `launchd.mjs install` (writes the plist, does not load it).
    public func launchdInstall(replace: Bool) async throws -> TwinLaunchdInstallOutcome {
        var args = ["install", "--label", entry.launchdLabel, "--config", entry.configURL.path, "--node", entry.nodeBin, "--json"]
        if replace { args.append("--replace") }
        let (json, exit) = try await node("scripts/launchd.mjs", args, acceptFailureJSON: true)
        if exit == 0, json["ok"]?.boolValue == true { return .installed(changed: json["changed"]?.boolValue ?? true) }
        if json["error"]?.stringValue == "exists_different" {
            return .existsDifferent(diff: json["diff"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        throw TwinScriptFailure(script: "launchd.mjs", code: json["error"]?.stringValue ?? "failed", exitCode: exit,
                                problems: json["problems"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    /// `launchd.mjs start|restart|stop|uninstall`.
    public func launchd(_ action: TwinLaunchdAction) async throws -> TwinLaunchdState {
        let (json, _) = try await node("scripts/launchd.mjs", [action.rawValue, "--label", entry.launchdLabel, "--json"])
        return TwinLaunchdState(json: json)
    }

    // MARK: api-instance.mjs

    /// Proves the process on the API port is this twin's gatekeeper (HMAC challenge) before any token is sent.
    ///
    /// - Returns: Whether the proof succeeded.
    /// - Throws: ``TwinCodeTrustFailure`` (the app's own check) or an integrity
    ///   ``TwinScriptFailure`` (exit 3, `code_dir_unsafe`) so the real reason is shown
    ///   instead of a bare "instance check failed". Either way no token is sent.
    public func verifyInstance() async throws -> Bool {
        let script = codeDir + "/scripts/api-instance.mjs"
        // An untrusted checker could always answer "verified": no proof, no token.
        try requireTrusted(script: script)
        let request = TwinProcessRequest(
            executable: entry.nodeBin,
            arguments: [script, "--state", entry.runtimeDir + "/state", "--check", String(entry.apiPort)],
            environment: environment.variables, workingDirectory: codeDir, timeout: .seconds(8)
        )
        let result = try? await runner.run(request)
        logger.log("twin.instance_check", "\(entry.id) exit=\(result?.exitCode ?? -1)")
        if let result, result.exitCode == 3 || String(decoding: result.stdout, as: UTF8.self).contains("code_dir_unsafe") {
            let json = (try? JSONValue.parse(result.stdout)) ?? .null
            throw TwinScriptFailure(script: "api-instance.mjs", code: json["error"]?.stringValue ?? "code_dir_unsafe", exitCode: result.exitCode,
                                    problems: json["problems"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        return result?.exitCode == 0
    }

    // MARK: install-profiles.sh

    /// Runs `install-profiles.sh <runtimeDir>` and returns its combined output (no secrets in it).
    public func installProfiles() async throws -> String {
        try requireTrusted(script: codeDir + "/scripts/install-profiles.sh")
        let request = TwinProcessRequest(
            executable: "/bin/bash",
            arguments: [codeDir + "/scripts/install-profiles.sh", entry.runtimeDir],
            // The script calls `node` by name: put only the twin's node directory in front of the system PATH.
            environment: environment.prependingPath((entry.nodeBin as NSString).deletingLastPathComponent), workingDirectory: codeDir, timeout: .seconds(120)
        )
        let result = try await runner.run(request)
        logger.log("twin.script", "\(request) exit=\(result.exitCode)")
        let text = String(decoding: result.stdout + result.stderr, as: UTF8.self)
        guard result.exitCode == 0 else {
            throw TwinScriptFailure(script: "install-profiles.sh", code: text.split(separator: "\n").last.map(String.init) ?? "failed", exitCode: result.exitCode)
        }
        return text
    }

    // MARK: Plumbing

    private func node(_ script: String, _ arguments: [String], stdin: Data? = nil, acceptFailureJSON: Bool = false, logStdout: Bool = true) async throws -> (JSONValue, Int32) {
        try requireTrusted(script: codeDir + "/" + script)
        let request = TwinProcessRequest(
            executable: entry.nodeBin,
            arguments: [codeDir + "/" + script] + arguments,
            environment: environment.variables,
            workingDirectory: codeDir,
            stdin: stdin,
            timeout: .seconds(30)
        )
        let result = try await runner.run(request)
        let name = (script as NSString).lastPathComponent
        var stdout = result.stdout
        defer { if !logStdout { stdout.resetBytes(in: 0..<stdout.count) } }
        logger.log("twin.script", "\(request) exit=\(result.exitCode)\(result.timedOut ? " timeout" : "")")
        let json = (try? JSONValue.parse(stdout)) ?? .null
        // Exit 3: the gatekeeper's integrity check refused its own code directory. Never
        // treated as an ordinary answer, even by callers that accept failure JSON.
        if result.exitCode == 3 || json["error"]?.stringValue == "code_dir_unsafe" {
            throw TwinScriptFailure(script: name, code: json["error"]?.stringValue ?? "code_dir_unsafe", exitCode: result.exitCode,
                                    problems: json["problems"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        if result.exitCode == 0, json != .null, json["ok"]?.boolValue != false { return (json, 0) }
        if acceptFailureJSON, json != .null { return (json, result.exitCode) }
        let code = json["error"]?.stringValue
            ?? (result.timedOut ? "timeout" : String(decoding: result.stderr.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        throw TwinScriptFailure(script: name, code: code.isEmpty ? "failed" : code, exitCode: result.exitCode)
    }

    private static func requireTokenName(_ name: String) throws {
        guard name.range(of: #"^[a-z0-9_-]{1,32}$"#, options: .regularExpression) != nil else {
            throw TwinScriptFailure(script: "api-token.mjs", code: "bad_name", exitCode: 0)
        }
    }

    private static func requireAbsolute(_ path: String, script: String) throws {
        guard TwinRegistryEntry.isSafeAbsolutePath(path) else {
            throw TwinScriptFailure(script: script, code: "path_must_be_absolute", exitCode: 0)
        }
    }
}

/// launchd actions other than install/status.
public enum TwinLaunchdAction: String, Sendable {
    /// Bootstrap (or kickstart if loaded; a running job keeps running).
    case start
    /// Bootstrap (or `kickstart -k` if loaded: the running job is killed and started again).
    case restart
    /// Bootout.
    case stop
    /// Stop and delete the plist.
    case uninstall
}
