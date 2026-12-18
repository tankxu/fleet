import Foundation

/// One child process to run: an absolute executable, an argument vector (no
/// shell), a complete environment, and optional stdin bytes.
///
/// Secrets travel only in ``stdin``. ``description`` (used by every log line
/// the data layer writes) prints the executable and arguments and never the
/// stdin bytes or the environment's values.
public struct TwinProcessRequest: Sendable, CustomStringConvertible {
    /// Absolute path of the program.
    public var executable: String
    /// Arguments, passed as-is (no shell).
    public var arguments: [String]
    /// The complete environment; nothing is inherited from Fleet.
    public var environment: [String: String]
    /// Working directory.
    public var workingDirectory: String
    /// Bytes written to the child's stdin, then stdin is closed. `nil` closes stdin immediately.
    public var stdin: Data?
    /// Wall-clock limit; the child is terminated after it.
    public var timeout: Duration

    /// Creates a request.
    public init(executable: String, arguments: [String], environment: [String: String], workingDirectory: String, stdin: Data? = nil, timeout: Duration = .seconds(30)) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.stdin = stdin
        self.timeout = timeout
    }

    public var description: String {
        let stdinNote = stdin == nil ? "" : " <stdin: \(stdin?.count ?? 0) bytes redacted>"
        return ([executable] + arguments).joined(separator: " ") + stdinNote
    }
}

/// What a finished child process produced.
public struct TwinProcessResult: Sendable, Equatable {
    /// Exit status (or 128 + signal when killed).
    public var exitCode: Int32
    /// stdout, capped at ``TwinProcessRunner/outputLimit``.
    public var stdout: Data
    /// stderr, capped.
    public var stderr: Data
    /// Whether the child was killed for exceeding its timeout.
    public var timedOut: Bool

    /// Creates a result.
    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

/// Runs child processes. The seam tests use to capture argv, env and stdin.
public protocol TwinProcessRunning: Sendable {
    /// Runs `request` to completion.
    ///
    /// - Throws: When the program cannot be launched.
    func run(_ request: TwinProcessRequest) async throws -> TwinProcessResult
}
