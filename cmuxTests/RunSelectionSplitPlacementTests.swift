import CmuxPanes
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// "Run" in the terminal context menu: split placement by workspace aspect
/// ratio, and how a selection becomes shell input.
@Suite struct RunSelectionSplitPlacementTests {
    private let placement = RunSelectionSplitPlacement()

    @Test func landscapeWorkspaceSplitsRight() {
        #expect(placement.direction(workspaceWidth: 1600, workspaceHeight: 900) == .right)
        #expect(placement.direction(workspaceWidth: 1000, workspaceHeight: 1000) == .right)
    }

    @Test func portraitWorkspaceSplitsDown() {
        #expect(placement.direction(workspaceWidth: 900, workspaceHeight: 1600) == .down)
    }

    @Test func selectionRunsOnceWithASingleTrailingNewline() {
        #expect(placement.shellInput(forSelection: "ls -la") == "ls -la\n")
        #expect(placement.shellInput(forSelection: "ls -la\n\n  ") == "ls -la\n")
    }

    @Test func multilineSelectionKeepsInteriorLines() {
        #expect(placement.shellInput(forSelection: "cd /tmp\nls\n") == "cd /tmp\nls\n")
    }

    @Test func blankSelectionDoesNotRun() {
        #expect(placement.shellInput(forSelection: "") == nil)
        #expect(placement.shellInput(forSelection: " \n\t") == nil)
    }
}
