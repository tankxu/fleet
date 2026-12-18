import Foundation
import Testing
@testable import CmuxTwins

@Suite struct TwinScriptsSecretTests {
    private static let secretValue = "ghp_SUPERSECRET_value_1234567890"
    private static let issued = "wta_ISSUED_plaintext_abcdefghijklmnopqrstuvwxyz"

    private func scripts(runner: RecordingRunner, logger: CapturingLogger) -> TwinScripts {
        TwinScripts(entry: .sample(), runner: runner, logger: logger,
                    environment: TwinScriptEnvironment(home: "/Users/someone", user: "someone"), trust: FixedTrust())
    }

    @Test func secretTravelsOnStdinOnlyNeverInArgvOrLogs() async throws {
        let runner = RecordingRunner { _ in
            RecordingRunner.json(#"{"ok":true,"path":"/Users/someone/.config/work-twin-demo/github-pat","set":true,"mode_ok":true,"mtime":"2026-12-13T04:00:00.000Z"}"#)
        }
        let logger = CapturingLogger()
        let status = try await scripts(runner: runner, logger: logger).setSecret(
            TwinSecret(Self.secretValue), at: "/Users/someone/.config/work-twin-demo/github-pat",
            config: "/Users/Shared/work-twin-demo/config.json")
        #expect(status.isSet && status.modeOK)
        let request = try #require(await runner.requests.first)
        #expect(request.arguments == ["/opt/work-twin/scripts/secret.mjs", "set", "/Users/someone/.config/work-twin-demo/github-pat",
                                      "--config", "/Users/Shared/work-twin-demo/config.json"])
        #expect(!request.arguments.joined(separator: " ").contains(Self.secretValue))
        #expect(!request.environment.values.joined(separator: " ").contains(Self.secretValue))
        #expect(request.stdin == Data(Self.secretValue.utf8))
        #expect(!request.description.contains(Self.secretValue))
        #expect(!logger.lines.isEmpty)
        #expect(logger.lines.allSatisfy { !$0.contains(Self.secretValue) })
    }

    @Test func issuedTokenNeverReachesLogsOrDescriptions() async throws {
        let runner = RecordingRunner { _ in
            RecordingRunner.json(#"{"name":"melo","identity":"api:melo","token":"\#(Self.issued)"}"#)
        }
        let logger = CapturingLogger()
        let issued = try await scripts(runner: runner, logger: logger).createToken(name: "melo", tokenFile: "/Users/someone/.config/work-twin-demo/api-tokens.json")
        #expect(issued.token.reveal() == Self.issued)
        #expect(issued.identity == "api:melo")
        #expect(logger.lines.allSatisfy { !$0.contains(Self.issued) })
        #expect(!String(describing: issued).contains(Self.issued))
        #expect(!"\(issued.token)".contains(Self.issued))
        var dumped = ""
        dump(issued, to: &dumped)
        #expect(!dumped.contains(Self.issued))
    }

    @Test func emptySecretIsRefusedWithoutRunningAnything() async throws {
        let runner = RecordingRunner { _ in RecordingRunner.json("{}") }
        await #expect(throws: TwinScriptFailure.self) {
            try await scripts(runner: runner, logger: CapturingLogger()).setSecret(TwinSecret("  \n"), at: "/x/y", config: "/x/config.json")
        }
        #expect(await runner.requests.isEmpty)
    }

    @Test func relativeSecretPathIsRefused() async throws {
        let runner = RecordingRunner { _ in RecordingRunner.json("{}") }
        await #expect(throws: TwinScriptFailure.self) {
            try await scripts(runner: runner, logger: CapturingLogger()).setSecret(TwinSecret("x"), at: "relative/path", config: "/x/config.json")
        }
        #expect(await runner.requests.isEmpty)
    }

    @Test func environmentIsBuiltFromScratch() async throws {
        setenv("WORK_TWIN_TEST", "1", 1)
        setenv("GH_TOKEN", "leak", 1)
        defer { unsetenv("WORK_TWIN_TEST"); unsetenv("GH_TOKEN") }
        let runner = RecordingRunner { _ in RecordingRunner.json(#"{"ok":true,"errors":[],"warnings":[]}"#) }
        let scripts = TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust())
        _ = try await scripts.checkConfig(at: "/Users/Shared/work-twin-demo/config.json")
        let request = try #require(await runner.requests.first)
        #expect(Set(request.environment.keys) == ["PATH", "HOME", "USER", "LANG"])
        #expect(request.environment["PATH"] == "/usr/bin:/bin")
        #expect(request.executable == "/opt/homebrew/bin/node")
        #expect(request.arguments == ["/opt/work-twin/src/cli.js", "check-config", "/Users/Shared/work-twin-demo/config.json"])
    }

    @Test func checkConfigFailureIsReturnedNotThrown() async throws {
        let runner = RecordingRunner { _ in
            RecordingRunner.json(#"{"ok":false,"errors":["没有可用的渠道：门卫会拒绝启动"],"warnings":["w"]}"#, exit: 1)
        }
        let result = try await scripts(runner: runner, logger: CapturingLogger()).checkConfig(at: "/x/config.json")
        #expect(!result.ok)
        #expect(result.errors == ["没有可用的渠道：门卫会拒绝启动"])
        #expect(result.warnings == ["w"])
    }

    @Test func unisolateRefusalsAreDistinguished() async throws {
        let cases: [(String, TwinUnisolateOutcome)] = [
            (#"{"ok":false,"error":"processes_remain","session_id":"x","pids":[12,34]}"#, .processesRemain(pids: [12, 34])),
            (#"{"ok":false,"error":"cannot_confirm","reason":"ps_failed"}"#, .cannotConfirm(reason: "ps_failed")),
            (#"{"ok":false,"error":"slot_busy","task":7}"#, .slotBusy(task: 7)),
            (#"{"ok":true,"profile":"research","slot":"slot-1","was_isolated":true}"#, .released(wasIsolated: true)),
        ]
        for (output, expected) in cases {
            let runner = RecordingRunner { _ in RecordingRunner.json(output, exit: output.contains("\"ok\":true") ? 0 : 1) }
            let outcome = try await scripts(runner: runner, logger: CapturingLogger()).unisolate(profile: "research", slot: 1)
            #expect(outcome == expected)
        }
    }

    @Test func launchdInstallReportsDiffAndNeverPassesTestOnlyOptions() async throws {
        let runner = RecordingRunner { _ in
            RecordingRunner.json(#"{"ok":false,"error":"exists_different","diff":["- <string>/old</string>","+ <string>/new</string>"]}"#, exit: 1)
        }
        let outcome = try await scripts(runner: runner, logger: CapturingLogger()).launchdInstall(replace: false)
        #expect(outcome == .existsDifferent(diff: ["- <string>/old</string>", "+ <string>/new</string>"]))
        let args = try #require(await runner.requests.first).arguments
        #expect(!args.contains("--launchctl") && !args.contains("--agents-dir") && !args.contains("--replace"))
        #expect(args.contains("--node"))
    }
}

@MainActor
@Suite struct TwinRestartTests {
    @Test func restartIsOneLaunchdRestartCall() async throws {
        let runner = RecordingRunner { request in
            if request.arguments.contains("restart") {
                return RecordingRunner.json(#"{"ok":true,"label":"land.levelup.work-twin-demo","plist_exists":true,"loaded":true,"running":true,"state":"running","pid":42}"#)
            }
            return RecordingRunner.json(#"{"ok":true,"plist_exists":true,"loaded":true,"running":true,"state":"running","pid":42}"#)
        }
        let services = TwinServices(location: TwinAdminLocation(bundleIdentifier: "tests", homeDirectory: URL(fileURLWithPath: "/tmp")),
                                    tokenStore: MemoryTokenStore(), runner: runner, logger: CapturingLogger(),
                                    transport: RecordingTransport(status: 503), openTerminal: { _ in })
        let model = TwinDetailModel(entry: .sample(), services: services, scripts: TwinScripts(entry: .sample(), runner: runner, logger: CapturingLogger(), trust: FixedTrust()))
        model.restart()
        for _ in 0..<100 where model.notice == nil { try await Task.sleep(for: .milliseconds(20)) }
        let launchdCalls = await runner.requests.filter { $0.arguments.first?.hasSuffix("launchd.mjs") == true }.map { $0.arguments[1] }
        #expect(launchdCalls.first == "restart")
        #expect(!launchdCalls.contains("stop") && !launchdCalls.contains("start"))
        #expect(model.notice == .launchd(TwinLaunchdState(plistExists: true, loaded: true, running: true, state: "running", pid: 42)))
        #expect(!model.restartPending)
    }
}
