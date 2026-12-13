import Foundation
@testable import CmuxTwins

/// A fresh temp directory removed when the value is dropped by the test.
struct TempDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-twins-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func mode(of path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func contents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }
}

/// Records every process request and answers with canned results.
actor RecordingRunner: TwinProcessRunning {
    private(set) var requests: [TwinProcessRequest] = []
    private let respond: @Sendable (TwinProcessRequest) -> TwinProcessResult

    init(respond: @escaping @Sendable (TwinProcessRequest) -> TwinProcessResult) {
        self.respond = respond
    }

    func run(_ request: TwinProcessRequest) async throws -> TwinProcessResult {
        requests.append(request)
        return respond(request)
    }

    static func json(_ text: String, exit: Int32 = 0) -> TwinProcessResult {
        TwinProcessResult(exitCode: exit, stdout: Data(text.utf8), stderr: Data())
    }
}

/// Collects log lines.
final class CapturingLogger: TwinAdminLogging, @unchecked Sendable {
    // Guarded by `lock`: log() is called from several actors in parallel tests.
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] { lock.withLock { storage } }

    func log(_ event: String, _ detail: String) {
        lock.withLock { storage.append(event + " " + detail) }
    }
}

/// Records requests; answers with a fixed status and body.
actor RecordingTransport: TwinHTTPTransport {
    private(set) var requests: [URLRequest] = []
    private let status: Int
    private let body: String
    private let responseURL: URL?

    init(status: Int = 200, body: String = #"{"ok":true}"#, responseURL: URL? = nil) {
        self.status = status
        self.body = body
        self.responseURL = responseURL
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = responseURL ?? request.url!
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

extension TwinRegistryEntry {
    static func sample(id: String = "demo", runtimeDir: String = "/Users/Shared/work-twin-demo") -> TwinRegistryEntry {
        TwinRegistryEntry(id: id, name: "Demo", runtimeDir: runtimeDir, codeDir: "/opt/work-twin",
                          apiPort: 18788, launchdLabel: "land.levelup.work-twin-demo", nodeBin: "/opt/homebrew/bin/node")
    }
}

/// Trust double: reports fixed problems (empty = trusted) and counts calls.
struct FixedTrust: TwinCodeTrustChecking {
    var problems: [TwinPathProblem] = []
    func problems(codeDir: String, script: String?, nodeBin: String) -> [TwinPathProblem] { problems }
}

extension TempDirectory {
    /// Runs /bin/chmod with arguments (ACL setup in tests).
    func chmod(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/chmod")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw POSIXError(.EPERM) }
    }

    /// A code directory with src/main.js and scripts/x.mjs, plus an executable named node.
    func makeCodeTree() throws -> (code: String, node: String) {
        let code = url.appendingPathComponent("code")
        for dir in ["src", "scripts", "bin"] {
            try FileManager.default.createDirectory(at: code.appendingPathComponent(dir), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        try Data("//".utf8).write(to: code.appendingPathComponent("src/main.js"))
        try Data("//".utf8).write(to: code.appendingPathComponent("scripts/x.mjs"))
        let node = code.appendingPathComponent("bin/node")
        try Data("#!/bin/sh\n".utf8).write(to: node)
        Darwin.chmod(node.path, 0o755)
        return (code.path, node.path)
    }
}
