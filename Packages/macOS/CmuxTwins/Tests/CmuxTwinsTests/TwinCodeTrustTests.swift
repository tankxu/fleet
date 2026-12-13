import Darwin
import Foundation
import Testing
@testable import CmuxTwins

@Suite(.serialized) struct TwinCodeTrustTests {
    private let check = TwinCodeTrustCheck()

    @Test func userOnlyTreeIsTrusted() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        #expect(check.problems(codeDir: code, script: code + "/scripts/x.mjs", nodeBin: node) == [])
    }

    @Test func groupWritableFileIsRefusedUnlessWheelOrAdmin() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        let file = code + "/src/main.js"
        chmod(file, 0o664)
        var info = stat()
        stat(file, &info)
        let problems = check.problems(codeDir: code, script: nil, nodeBin: node)
        if TwinCodeTrustCheck.trustedGroupIDs.contains(info.st_gid) {
            #expect(problems.isEmpty)
        } else {
            #expect(problems.contains(TwinPathProblem(path: try #require(TwinCodeTrustCheck.realpath(file)), reason: .groupWritable(info.st_gid))))
        }
    }

    @Test func otherWritableDirectoryIsRefusedButStickyIsAllowed() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        let dir = try #require(TwinCodeTrustCheck.realpath(code + "/scripts"))
        chmod(dir, 0o777)
        #expect(check.problems(codeDir: code, script: nil, nodeBin: node).contains(TwinPathProblem(path: dir, reason: .otherWritable)))
        chmod(dir, 0o1757)
        #expect(!check.problems(codeDir: code, script: nil, nodeBin: node).contains { $0.path == dir })
    }

    @Test func aclGrantingWriteToAnotherUserIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        let script = code + "/scripts/x.mjs"
        try temp.chmod("+a", "user:nobody allow write,append", script)
        let problems = check.problems(codeDir: code, script: script, nodeBin: node)
        #expect(problems.contains { $0.reason == .aclGrantsWrite("user:nobody") })
    }

    @Test func inheritedDirectoryAclForAnotherUserIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        // Same shape as /Users/Shared/LocalDev's builder entry.
        try temp.chmod("+a", "user:nobody allow list,add_file,search,delete,add_subdirectory,file_inherit,directory_inherit", code)
        #expect(check.problems(codeDir: code, script: nil, nodeBin: node).contains { $0.reason == .aclGrantsWrite("user:nobody") })
    }

    @Test func aclForTheUserThemselfOrReadOnlyIsFine() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        try temp.chmod("+a", "user:\(NSUserName()) allow write,delete", code + "/src/main.js")
        try temp.chmod("+a", "user:nobody allow read", code + "/scripts/x.mjs")
        try temp.chmod("+a", "user:nobody deny write", code + "/scripts")
        #expect(check.problems(codeDir: code, script: nil, nodeBin: node) == [])
    }

    @Test func aclForAGroupIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        try temp.chmod("+a", "group:everyone allow delete", code + "/src/main.js")
        #expect(check.problems(codeDir: code, script: nil, nodeBin: node).contains { $0.reason == .aclGrantsWrite("group:everyone") })
    }

    @Test func untrustedNodeIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        chmod(node, 0o777)
        #expect(check.problems(codeDir: code, script: nil, nodeBin: node).contains { $0.reason == .otherWritable })
    }

    @Test func missingScriptFailsClosed() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        #expect(check.problems(codeDir: code, script: code + "/scripts/none.mjs", nodeBin: node).contains { $0.reason == .unreadable(ENOENT) })
    }

    @Test func scriptsDoNotRunWhenCodeIsUntrusted() async throws {
        let runner = RecordingRunner { _ in RecordingRunner.json(#"{"ok":true,"errors":[],"warnings":[]}"#) }
        let bad = FixedTrust(problems: [TwinPathProblem(path: "/opt/work-twin/scripts/secret.mjs", reason: .aclGrantsWrite("user:builder"))])
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: bad)
        await #expect(throws: TwinCodeTrustFailure.self) { try await scripts.checkConfig(at: "/x/config.json") }
        await #expect(throws: TwinCodeTrustFailure.self) {
            try await scripts.setSecret(TwinSecret("s3cret"), at: "/Users/x/.config/t/bot-token", config: "/x/config.json")
        }
        await #expect(throws: TwinCodeTrustFailure.self) { try await scripts.installProfiles() }
        // The instance check is what lets the token go out: untrusted code never "verifies",
        // and the reason is reported instead of a bare "not verified".
        await #expect(throws: TwinCodeTrustFailure.self) { _ = try await scripts.verifyInstance() }
        #expect(await runner.requests.isEmpty)
        #expect(TwinAdminIssue(TwinCodeTrustFailure(problems: bad.problems)) == .codeUntrusted(bad.problems))
    }

    @Test func gatekeeperCodeDirUnsafeIsReported() async throws {
        let runner = RecordingRunner { _ in RecordingRunner.json(#"{"ok":false,"error":"code_dir_unsafe"}"#, exit: 1) }
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust())
        await #expect(throws: TwinScriptFailure(script: "launchd.mjs", code: "code_dir_unsafe", exitCode: 1)) { try await scripts.launchd(.start) }
    }

    @Test func codeDirInsideTheWorkspaceIsInvalidEvenThroughASymlink() throws {
        var entry = TwinRegistryEntry.sample()
        entry.codeDir = "/Users/Shared/LocalDev/warmup/work-twin"
        #expect(entry.validate().contains(.codeDirInWorkspace))
        let temp = try TempDirectory()
        defer { temp.remove() }
        let link = temp.url.appendingPathComponent("code").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: TwinRegistryEntry.workspaceRoot)
        if TwinCodeTrustCheck.realpath(link) == TwinRegistryEntry.workspaceRoot {
            entry.codeDir = link
            #expect(entry.validate().contains(.codeDirInWorkspace))
        }
        entry.codeDir = TwinRegistryEntry.defaultCodeDir
        #expect(!entry.validate().contains(.codeDirInWorkspace))
    }
}

@Suite struct TwinRuntimeDirectoryTests {
    @Test func createsWith0755AndOwnsIt() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let path = temp.url.appendingPathComponent("rt").path
        try TwinRuntimeDirectory().prepare(path)
        #expect(try temp.mode(of: path) == 0o755)
        #expect(TwinRuntimeDirectory().problems(at: path).isEmpty)
    }

    @Test func existingEmptyOwnDirectoryIsAccepted() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let path = temp.url.appendingPathComponent("rt").path
        mkdir(path, 0o755)
        try TwinRuntimeDirectory().prepare(path)
    }

    @Test func existingNonEmptyDirectoryIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let path = temp.url.appendingPathComponent("rt").path
        mkdir(path, 0o755)
        FileManager.default.createFile(atPath: path + "/planted", contents: Data())
        #expect(throws: TwinRuntimeDirectory.Problem.notEmpty) { try TwinRuntimeDirectory().prepare(path) }
    }

    @Test func existingDirectoryWithAclIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let path = temp.url.appendingPathComponent("rt").path
        mkdir(path, 0o755)
        try temp.chmod("+a", "user:nobody allow add_file", path)
        #expect(throws: TwinRuntimeDirectory.Problem.hasACL) { try TwinRuntimeDirectory().prepare(path) }
    }

    @Test func groupWritableDirectoryIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let path = temp.url.appendingPathComponent("rt").path
        mkdir(path, 0o775)
        chmod(path, 0o775)
        #expect(throws: TwinRuntimeDirectory.Problem.writableByOthers) { try TwinRuntimeDirectory().prepare(path) }
    }

    @Test func someoneElsesDirectoryIsRefused() throws {
        // A directory owned by another uid, as a builder-planted one would be.
        #expect(TwinRuntimeDirectory(uid: getuid() + 1).problems(at: NSTemporaryDirectory()).contains(.notOwned(getuid())))
    }

    @Test func missingParentIsNotCreated() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        #expect(throws: TwinRuntimeDirectory.Problem.parentMissing) { try TwinRuntimeDirectory().prepare(temp.url.path + "/a/b") }
    }

    @Test func boundedBufferStopsAtTheLimit() throws {
        var buffer = TwinBoundedBuffer(limit: 3)
        for byte in [UInt8(1), 2, 3] { try buffer.append(byte) }
        #expect(throws: TwinAPIError.tooLarge) { try buffer.append(4) }
        #expect(buffer.data.count == 3)
    }
}

@Suite struct TwinIntegrityRefusalTests {
    @Test func exitCode3IsAnIntegrityRefusalWithProblems() async throws {
        let runner = RecordingRunner { _ in
            RecordingRunner.json(#"{"ok":false,"error":"code_dir_unsafe","problems":["/x/src：其他人可写"],"count":1}"#, exit: 3)
        }
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust())
        // check-config accepts failure JSON, but never an integrity refusal.
        do {
            _ = try await scripts.checkConfig(at: "/x/config.json")
            Issue.record("expected a refusal")
        } catch let failure as TwinScriptFailure {
            #expect(failure.isIntegrityRefusal)
            #expect(failure.exitCode == 3)
            #expect(failure.problems == ["/x/src：其他人可写"])
        }
    }

    @Test func symlinkInsideCodeDirIsRefused() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        try FileManager.default.createSymbolicLink(atPath: code + "/src/link.js", withDestinationPath: code + "/src/main.js")
        #expect(TwinCodeTrustCheck().problems(codeDir: code, script: nil, nodeBin: node).contains { $0.reason == .symlinkInCode })
    }
}

@Suite struct TwinIntegrityPropagationTests {
    private static let unsafe = #"{"ok":false,"error":"code_dir_unsafe","problems":["/Users/Shared/work-twin/code/src：其他人可写"],"count":1}"#

    @Test func instanceCheckExit3IsReportedNotMaskedAsUnverified() async throws {
        let runner = RecordingRunner { _ in RecordingRunner.json(Self.unsafe, exit: 3) }
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust())
        await #expect(throws: TwinScriptFailure(script: "api-instance.mjs", code: "code_dir_unsafe", exitCode: 3,
                                                problems: ["/Users/Shared/work-twin/code/src：其他人可写"])) {
            _ = try await scripts.verifyInstance()
        }
        // Through the API client: the real reason surfaces and no token is sent.
        let transport = RecordingTransport()
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788), token: { TwinSecret("wta_owner") },
                                   verifyInstance: { try await scripts.verifyInstance() }, transport: transport)
        do {
            _ = try await client.health()
            Issue.record("expected failure")
        } catch let failure as TwinScriptFailure {
            #expect(failure.isIntegrityRefusal && failure.problems.count == 1)
            #expect(TwinAdminIssue(failure) == .script(failure))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func checkConfigExit3ReachesTheWriterCaller() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let url = temp.url.appendingPathComponent("config.json")
        try SecureFileWriter().write(Data("{}".utf8), to: url)
        let runner = RecordingRunner { _ in RecordingRunner.json(Self.unsafe, exit: 3) }
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust())
        let writer = TwinConfigWriter(checker: { try await scripts.checkConfig(at: $0) })
        do {
            try await writer.write(.object(["owner": .string("x")]), to: url)
            Issue.record("expected failure")
        } catch let failure as TwinScriptFailure {
            #expect(failure.isIntegrityRefusal)
            #expect(failure.problems == ["/Users/Shared/work-twin/code/src：其他人可写"])
        }
        #expect(try Data(contentsOf: url) == Data("{}".utf8))
        #expect(try temp.contents() == ["config.json"])
    }

    @Test func offlineStatusCarriesTheAlertTail() throws {
        let json = try JSONValue.parse(Data(#"{"ok":true,"slots":[],"recent_tasks":[],"alerts":["2026-12-13T05:44:35Z refused to start: config: github.readTokenFile 必填","（已隐去）"]}"#.utf8))
        #expect(TwinOfflineStatus(json: json).alertLines == ["2026-12-13T05:44:35Z refused to start: config: github.readTokenFile 必填", "（已隐去）"])
    }

    @Test func onlyTheAlertsFieldIsRead() throws {
        let json = try JSONValue.parse(Data(#"{"ok":true,"slots":[],"recent_tasks":[],"alert_lines":["x"],"recent_alerts":["y"]}"#.utf8))
        #expect(TwinOfflineStatus(json: json).alertLines.isEmpty)
        let many = try JSONValue.parse(Data(("{\"alerts\":[" + (1...15).map { "\"l\($0)\"" }.joined(separator: ",") + "]}").utf8))
        #expect(TwinOfflineStatus(json: many).alertLines == (6...15).map { "l\($0)" })
    }
}
