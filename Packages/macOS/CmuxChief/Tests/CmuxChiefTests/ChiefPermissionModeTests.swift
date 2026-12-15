import Testing
@testable import CmuxChief

@Suite struct ChiefPermissionModeTests {
    @Test func newInstallsDefaultToAuto() {
        #expect(ChiefPermissionMode.default == .auto)
        #expect(ChiefPermissionMode.migrated(stored: nil, legacyBypass: false) == .auto)
        #expect(ChiefPermissionMode.migrated(stored: "", legacyBypass: false) == .auto)
    }

    @Test func theOldBypassSwitchMigratesToBypass() {
        #expect(ChiefPermissionMode.migrated(stored: nil, legacyBypass: true) == .bypass)
        // An explicit choice wins over the old switch.
        #expect(ChiefPermissionMode.migrated(stored: "approve", legacyBypass: true) == .approve)
        #expect(ChiefPermissionMode.migrated(stored: "auto", legacyBypass: true) == .auto)
    }

    @Test func lenientParsingAcceptsHarnessNamesAndFallsBackToTheDefault() {
        #expect(ChiefPermissionMode(lenient: "approve") == .approve)
        #expect(ChiefPermissionMode(lenient: "default") == .approve)
        #expect(ChiefPermissionMode(lenient: " Auto\n") == .auto)
        #expect(ChiefPermissionMode(lenient: "bypassPermissions") == .bypass)
        #expect(ChiefPermissionMode(lenient: "bypass") == .bypass)
        #expect(ChiefPermissionMode(lenient: "plan") == .auto)
        #expect(ChiefPermissionMode(lenient: nil) == .auto)
    }

    @Test func harnessValuesPerMode() {
        #expect(ChiefPermissionMode.approve.claudePermissionMode == "default")
        #expect(ChiefPermissionMode.auto.claudePermissionMode == "auto")
        #expect(ChiefPermissionMode.bypass.claudePermissionMode == "bypassPermissions")
        #expect(ChiefPermissionMode.approve.codexApprovalPolicy == "untrusted")
        #expect(ChiefPermissionMode.auto.codexApprovalPolicy == "on-request")
        #expect(ChiefPermissionMode.bypass.codexApprovalPolicy == "never")
        #expect(ChiefPermissionMode.auto.codexSandbox == "workspace-write")
        #expect(ChiefPermissionMode.bypass.codexSandbox == "danger-full-access")
        #expect(ChiefPermissionMode.allCases.filter(\.skipsApprovals) == [.bypass])
    }

    @Test func makeBrainHonorsTheMode() {
        let claude = ChiefHarness.claude.makeBrain(model: nil, effort: nil, permissionMode: .auto)
        #expect(claude is ClaudeCodeBrain)
        let codex = ChiefHarness.codex.makeBrain(model: nil, effort: nil, permissionMode: .bypass)
        #expect(codex is CodexAppServerBrain)
    }

    @Test func theSystemPromptDescribesTheMode() {
        let approve = FleetChiefPrompt(context: .init(permissionMode: .approve)).build()
        #expect(approve.contains("shows the user an approval card"))
        #expect(!approve.contains("auto permission mode"))
        #expect(!approve.contains("without approval cards"))

        let auto = FleetChiefPrompt(context: .init(permissionMode: .auto)).build()
        #expect(auto.contains("auto permission mode"))
        #expect(auto.contains("approval card"))
        #expect(!auto.contains("without approval cards"))

        let bypass = FleetChiefPrompt(context: .init(permissionMode: .bypass)).build()
        #expect(bypass.contains("without approval cards"))
        #expect(!bypass.contains("auto permission mode"))

        // Every mode keeps the agents' own prompts untouched.
        for prompt in [approve, auto, bypass] {
            #expect(prompt.contains("never add a permission-bypass flag unless the user asks"))
        }
        #expect(FleetChiefPrompt(context: .init()).build() == approve)
    }
}
