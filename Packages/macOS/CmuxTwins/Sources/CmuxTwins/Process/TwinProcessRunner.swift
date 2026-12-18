import Foundation

/// ``TwinProcessRunning`` backed by Foundation `Process`.
///
/// The executable must be an absolute path; there is no `PATH` lookup and
/// no shell. Output is read concurrently with the child so a chatty child
/// cannot block on a full pipe, and capped at ``outputLimit``.
public struct TwinProcessRunner: TwinProcessRunning {
    /// Maximum bytes kept from stdout and from stderr.
    public static let outputLimit = 4 * 1024 * 1024

    /// Creates a runner.
    public init() {}

    public func run(_ request: TwinProcessRequest) async throws -> TwinProcessResult {
        guard request.executable.hasPrefix("/") else { throw TwinProcessError.executableNotAbsolute }
        guard FileManager.default.isExecutableFile(atPath: request.executable) else {
            throw TwinProcessError.executableMissing(request.executable)
        }
        let child = ChildProcess(request: request)
        return try await withTaskCancellationHandler {
            try await child.start()
        } onCancel: {
            child.terminate()
        }
    }
}

/// Why a process could not be run.
public enum TwinProcessError: Error, Equatable, Sendable {
    /// The executable path is relative.
    case executableNotAbsolute
    /// The executable does not exist or is not executable.
    case executableMissing(String)
    /// `Process.run()` failed.
    case launchFailed(String)
}

/// One running child. `@unchecked Sendable`: `process` is configured once
/// before launch and afterwards only `terminate()` (thread-safe in Foundation)
/// is called from other threads; all reads happen on the private queue.
private final class ChildProcess: @unchecked Sendable {
    private let request: TwinProcessRequest
    private let process = Process()

    init(request: TwinProcessRequest) {
        self.request = request
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func start() async throws -> TwinProcessResult {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = URL(fileURLWithPath: request.workingDirectory, isDirectory: true)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            throw TwinProcessError.launchFailed(String(describing: error))
        }
        // stdin: write the bytes (if any) and close so the child sees EOF.
        let input = request.stdin
        let stdinHandle = stdinPipe.fileHandleForWriting
        let timeout = request.timeout
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return false }
            self?.terminate()
            return true
        }
        async let out = Self.drain(stdoutPipe.fileHandleForReading)
        async let err = Self.drain(stderrPipe.fileHandleForReading)
        await Self.feed(input, to: stdinHandle)
        let (stdout, stderr) = await (out, err)
        let status = await Self.wait(for: process)
        watchdog.cancel()
        let timedOut = await watchdog.value
        return TwinProcessResult(exitCode: status, stdout: stdout, stderr: stderr, timedOut: timedOut)
    }

    private static func feed(_ data: Data?, to handle: FileHandle) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if let data, !data.isEmpty { try? handle.write(contentsOf: data) }
                try? handle.close()
                continuation.resume()
            }
        }
    }

    private static func drain(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var collected = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    if collected.count < TwinProcessRunner.outputLimit {
                        collected.append(chunk.prefix(TwinProcessRunner.outputLimit - collected.count))
                    }
                }
                try? handle.close()
                continuation.resume(returning: collected)
            }
        }
    }

    private static func wait(for process: Process) async -> Int32 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                process.waitUntilExit()
                let code = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
                continuation.resume(returning: code)
            }
        }
    }
}
