import Foundation
import Testing
@testable import CmuxTwins

@Suite struct TwinProcessRunnerTests {
    @Test func passesArgumentsVerbatimAndStdin() async throws {
        let result = try await TwinProcessRunner().run(TwinProcessRequest(
            executable: "/bin/sh", arguments: ["-c", "printf '%s|' \"$@\"; cat", "sh", "a b", "$(echo no)", ";rm"],
            environment: ["PATH": "/usr/bin:/bin"], workingDirectory: "/", stdin: Data("from-stdin".utf8)))
        #expect(result.exitCode == 0)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "a b|$(echo no)|;rm|from-stdin")
    }

    @Test func relativeExecutableIsRefused() async throws {
        await #expect(throws: TwinProcessError.executableNotAbsolute) {
            try await TwinProcessRunner().run(TwinProcessRequest(executable: "node", arguments: [], environment: [:], workingDirectory: "/"))
        }
    }

    @Test func timeoutKillsTheChild() async throws {
        let result = try await TwinProcessRunner().run(TwinProcessRequest(
            executable: "/bin/sleep", arguments: ["10"], environment: [:], workingDirectory: "/", timeout: .milliseconds(300)))
        #expect(result.timedOut)
        #expect(result.exitCode != 0)
    }

    @Test func secureWriterTempFileIsMode600FromTheStart() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let target = temp.url.appendingPathComponent("secret-ish")
        let tempFile = try SecureFileWriter().writeTemporary(Data("x".utf8), besides: target)
        #expect(try temp.mode(of: tempFile.path) == 0o600)
        SecureFileWriter().discard(tempFile)
        #expect(try temp.contents().isEmpty)
    }
}
