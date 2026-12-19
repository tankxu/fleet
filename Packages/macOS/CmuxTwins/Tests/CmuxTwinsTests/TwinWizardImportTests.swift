import Darwin
import Foundation
import Testing
@testable import CmuxTwins

/// In-memory owner token store.
final class MemoryTokenStore: TwinOwnerTokenStoring, @unchecked Sendable {
    // Guarded by `lock`.
    private let lock = NSLock()
    private var items: [String: TwinSecret] = [:]
    func token(service: String) throws -> TwinSecret? { lock.withLock { items[service] } }
    func save(_ token: TwinSecret, service: String) throws { lock.withLock { items[service] = token } }
    func delete(service: String) throws { _ = lock.withLock { items.removeValue(forKey: service) } }
}

@MainActor
@Suite(.serialized) struct TwinWizardImportTests {
    private func services(home: URL, runner: RecordingRunner) -> TwinServices {
        TwinServices(location: TwinAdminLocation(bundleIdentifier: "com.cmuxterm.app.debug.tests", homeDirectory: home),
                     tokenStore: MemoryTokenStore(), runner: runner, logger: CapturingLogger(),
                     transport: RecordingTransport(), home: home.path, openTerminal: { _ in }, portIsFree: { _ in true })
    }

    @Test func noSpecialCaseForTheProductionId() {
        #expect(TwinRegistryEntry.defaultSecretDir(for: "work-twin", home: "/Users/x") == "/Users/x/.config/work-twin-work-twin")
        #expect(TwinWizardModel.defaultLabel(for: "work-twin") == "land.levelup.work-twin-work-twin")
        #expect(TwinWizardModel(services: services(home: URL(fileURLWithPath: "/tmp"), runner: RecordingRunner { _ in RecordingRunner.json("{}") }),
                                existing: [], onCreated: { _ in }).codeDir == "/Users/Shared/work-twin/code")
    }

    @Test func wizardRefusesExistingOrRegisteredSecretPaths() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let home = temp.url
        // A registered twin whose config names a bot token file.
        let runtime = temp.url.appendingPathComponent("prod").path
        mkdir(runtime, 0o755)
        let prodToken = temp.url.appendingPathComponent("prod-secrets/bot-token").path
        try SecureFileWriter().write(Data(#"{"gateway":{"tokenFile":"\#(prodToken)"},"api":{"tokenFile":"\#(temp.url.path)/prod-secrets/api-tokens.json"}}"#.utf8),
                                     to: URL(fileURLWithPath: runtime + "/config.json"))
        var prod = TwinRegistryEntry.sample(id: "prod", runtimeDir: runtime)
        prod.launchdLabel = "land.levelup.prod"
        prod.apiPort = 8787
        let runner = RecordingRunner { _ in RecordingRunner.json(#"{"ok":true}"#) }
        let wizard = TwinWizardModel(services: services(home: home, runner: runner), existing: [prod], onCreated: { _ in })
        wizard.twinID = "demo"
        wizard.name = "Demo"
        wizard.runtimeDir = temp.url.appendingPathComponent("rt").path
        // Point one secret at the registered twin's file and one at an existing file.
        wizard.draft.secretPaths[.levelupToken] = prodToken
        let existing = temp.url.appendingPathComponent("already-here").path
        FileManager.default.createFile(atPath: existing, contents: Data())
        wizard.draft.secretPaths[.githubCommentToken] = existing
        await wizard.checkConflicts()
        #expect(wizard.conflicts.contains(.secretPathRegistered(prodToken, "Demo")))
        #expect(wizard.conflicts.contains(.secretPathExists(existing)))
        // create() refuses before touching anything: no runtime dir, no token, no scripts.
        wizard.step = .confirm
        wizard.create()
        for _ in 0..<50 where wizard.phase != .failed { try await Task.sleep(for: .milliseconds(20)) }
        #expect(wizard.phase == .failed)
        #expect(!FileManager.default.fileExists(atPath: wizard.runtimeDir))
        #expect(await runner.requests.allSatisfy { !$0.arguments.contains { $0.hasSuffix("api-token.mjs") || $0.hasSuffix("secret.mjs") } })
    }

    @Test func wizardRefusesAnExistingRuntimeDirectoryThatIsNotEmpty() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let wizard = TwinWizardModel(services: services(home: temp.url, runner: RecordingRunner { _ in RecordingRunner.json("{}") }), existing: [], onCreated: { _ in })
        wizard.twinID = "demo"
        wizard.runtimeDir = temp.url.appendingPathComponent("rt").path
        mkdir(wizard.runtimeDir, 0o755)
        FileManager.default.createFile(atPath: wizard.runtimeDir + "/planted", contents: Data())
        await wizard.checkConflicts()
        #expect(wizard.conflicts.contains(.runtimeDirUnsafe(.notEmpty)))
    }

    @Test func importWritesOnlyTheRegistry() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let (code, node) = try temp.makeCodeTree()
        let runtime = temp.url.appendingPathComponent("rt").path
        mkdir(runtime, 0o755)
        let configURL = URL(fileURLWithPath: runtime + "/config.json")
        let configBytes = Data(#"{"api":{"port":18799,"tokenFile":"/nonexistent/api-tokens.json"}}"#.utf8)
        try SecureFileWriter().write(configBytes, to: configURL)
        let runner = RecordingRunner { _ in RecordingRunner.json(#"{"ok":true}"#) }
        let services = services(home: temp.url, runner: runner)
        var imported: TwinRegistryEntry?
        let model = TwinImportModel(services: services, existing: []) { imported = $0 }
        model.twinID = "prod"
        model.name = "Prod"
        model.runtimeDir = runtime
        model.codeDir = code
        model.nodeBin = node
        model.launchdLabel = "land.levelup.prod"
        model.readPortFromConfig()
        #expect(model.apiPort == 18799)
        model.importTwin()
        for _ in 0..<50 where imported == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.problems == [])
        #expect(imported?.id == "prod")
        #expect(try await services.registry.load().twins.map(\.id) == ["prod"])
        // No script ran (so no token, secret or config write), and config.json is byte-identical.
        #expect(await runner.requests.isEmpty)
        #expect(try Data(contentsOf: configURL) == configBytes)
        #expect(try services.tokenStore.token(service: services.location.keychainService(twinID: "prod")) == nil)
    }

    @Test func importRefusesCodeInTheWorkspaceAndMissingConfig() throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let model = TwinImportModel(services: services(home: temp.url, runner: RecordingRunner { _ in RecordingRunner.json("{}") }), existing: []) { _ in }
        #expect(model.codeDir == "/Users/Shared/work-twin/code")
        model.twinID = "prod"
        model.name = "Prod"
        model.runtimeDir = temp.url.path + "/nothing"
        model.codeDir = "/Users/Shared/LocalDev/warmup/work-twin"
        model.check()
        #expect(model.problems.contains(.invalid(.codeDirInWorkspace)))
        #expect(model.problems.contains(.noConfig))
    }

    @Test func wizardPicksAFreePortItself() {
        var a = TwinRegistryEntry.sample(id: "a", runtimeDir: "/tmp/a")
        a.apiPort = 8787
        var b = TwinRegistryEntry.sample(id: "b", runtimeDir: "/tmp/b")
        b.apiPort = 8788
        #expect(TwinWizardModel.pickPort(existing: [a, b], isFree: { _ in true }) == 8789)
        #expect(TwinWizardModel.pickPort(existing: [a, b], isFree: { $0 != 8789 }) == 8790)
        #expect(TwinWizardModel.pickPort(existing: [a, b], isFree: { _ in true }, avoiding: [8789]) == 8790)
    }
}
