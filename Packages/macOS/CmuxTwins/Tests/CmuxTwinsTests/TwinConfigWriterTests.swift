import Foundation
import Testing
@testable import CmuxTwins

@Suite struct TwinConfigWriterTests {
    private func makeConfig(in temp: TempDirectory) throws -> URL {
        let url = temp.url.appendingPathComponent("config.json")
        try SecureFileWriter().write(Data(#"{"owner":"tank","people":{"tank":{"name":"Tank","ids":["api:tank"]}}}"#.utf8), to: url)
        return url
    }

    @Test func rejectedConfigIsNotWrittenAndTempIsRemoved() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let url = try makeConfig(in: temp)
        let before = try Data(contentsOf: url)
        let checked = CheckedPaths()
        let writer = TwinConfigWriter(checker: { path in
            await checked.add(path)
            return TwinCheckResult(ok: false, errors: ["config: owner 必须在 people 里"], warnings: [])
        })
        let result = try await writer.write(.object(["owner": .string("nobody")]), to: url)
        #expect(!result.ok)
        #expect(result.errors == ["config: owner 必须在 people 里"])
        #expect(try Data(contentsOf: url) == before)
        #expect(try temp.contents() == ["config.json"])
        // The checker saw a temp file next to config.json, not config.json itself.
        let path = try #require(await checked.paths.first)
        #expect(path != url.path)
        #expect(URL(fileURLWithPath: path).deletingLastPathComponent() == url.deletingLastPathComponent())
    }

    @Test func checkerFailureLeavesConfigUntouched() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let url = try makeConfig(in: temp)
        let before = try Data(contentsOf: url)
        let writer = TwinConfigWriter(checker: { _ in throw TwinScriptFailure(script: "cli.js", code: "boom", exitCode: 1) })
        await #expect(throws: TwinScriptFailure.self) { try await writer.write(.object([:]), to: url) }
        #expect(try Data(contentsOf: url) == before)
        #expect(try temp.contents() == ["config.json"])
    }

    @Test func acceptedConfigIsInstalledWithExactlyTheCheckedBytesAndMode600() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let url = try makeConfig(in: temp)
        let seen = CheckedPaths()
        let writer = TwinConfigWriter(checker: { path in
            await seen.add(path)
            await seen.remember(try Data(contentsOf: URL(fileURLWithPath: path)))
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber == 0o600)
            return TwinCheckResult(ok: true, errors: [], warnings: [])
        })
        let document: JSONValue = .object(["owner": .string("tank"), "api": .object(["port": .number(18788)])])
        let result = try await writer.write(document, to: url)
        #expect(result.ok)
        #expect(try Data(contentsOf: url) == (await seen.data))
        #expect(try temp.mode(of: url.path) == 0o600)
        #expect(try temp.contents() == ["config.json"])
        #expect(try JSONValue.parse(Data(contentsOf: url)).value(at: "api.port")?.intValue == 18788)
    }

    @Test func beforeCheckRunsAgainstTempFileAndAbortsOnFailure() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let url = try makeConfig(in: temp)
        let before = try Data(contentsOf: url)
        let writer = TwinConfigWriter(checker: { _ in TwinCheckResult(ok: true, errors: [], warnings: []) })
        await #expect(throws: TwinScriptFailure.self) {
            try await writer.write(.object([:]), to: url) { path in
                #expect(path != url.path)
                throw TwinScriptFailure(script: "secret.mjs", code: "parent_dir_unsafe", exitCode: 1)
            }
        }
        #expect(try Data(contentsOf: url) == before)
        #expect(try temp.contents() == ["config.json"])
    }

    @Test func draftWritesOnlyChangedFields() throws {
        let raw = try JSONValue.parse(Data(#"{"owner":"tank","people":{"tank":{"name":"Tank","ids":["api:tank"]}},"egress":{"maxGroupText":100}}"#.utf8))
        let baseline = TwinConfigDraft(raw: raw)
        var draft = baseline
        draft.apiPort = 18788
        let result = draft.apply(to: raw, baseline: baseline)
        // Only api.port was added; no merged defaults (sessions, telegram, …) leaked in.
        var expected = raw
        expected = expected.setting(.number(18788), at: "api.port")
        #expect(result == expected)
        #expect(result["sessions"] == nil)
        #expect(result.value(at: "egress.maxGroupText")?.intValue == 100)
    }

    @Test func telegramModeKeepsWebhookFlagConsistent() throws {
        let raw = JSONValue.object([:])
        let baseline = TwinConfigDraft(raw: raw)
        var draft = baseline
        draft.telegramMode = "webhook"
        let result = draft.apply(to: raw, baseline: baseline)
        #expect(result.value(at: "telegram.mode")?.stringValue == "webhook")
        #expect(result.value(at: "telegram.webhook.enabled")?.boolValue == true)
    }
}

actor CheckedPaths {
    private(set) var paths: [String] = []
    private(set) var data = Data()
    func add(_ path: String) { paths.append(path) }
    func remember(_ data: Data) { self.data = data }
}
