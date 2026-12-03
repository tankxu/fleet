import AppKit
import CmuxChief
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct ChiefPlacementTests {
    private let window = NSRect(x: 0, y: 0, width: 1600, height: 1000)
    private let screen = NSRect(x: 0, y: 0, width: 1600, height: 1000)
    private let size = NSSize(width: 380, height: 540)

    @Test func theUsersSpotWinsWhenItDoesNotCoverTheFocus() {
        let anchor = NSRect(x: 1200, y: 40, width: 380, height: 540)
        let focus = NSRect(x: 0, y: 0, width: 800, height: 1000)
        let frame = ChiefPanelController.bestFrame(size: size, avoiding: focus, within: window, screen: screen, anchor: anchor)
        #expect(frame.origin == anchor.origin)
    }

    @Test func movesToACornerOffTheFocusedPane() {
        let anchor = NSRect(x: 1200, y: 40, width: 380, height: 540)
        // The user works in the right half: the anchor covers it.
        let focus = NSRect(x: 800, y: 0, width: 800, height: 1000)
        let frame = ChiefPanelController.bestFrame(size: size, avoiding: focus, within: window, screen: screen, anchor: anchor)
        #expect(ChiefPanelController.overlapShare(frame, focus) == 0)
        #expect(frame.minX < 800)
    }

    @Test func staysOnScreen() {
        let focus = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let frame = ChiefPanelController.bestFrame(size: size, avoiding: focus, within: window, screen: screen, anchor: nil)
        #expect(screen.contains(frame))
    }

    @Test func overlapShareIsAShareOfThePanel() {
        let panel = NSRect(x: 0, y: 0, width: 100, height: 100)
        #expect(ChiefPanelController.overlapShare(panel, NSRect(x: 50, y: 0, width: 100, height: 100)) == 0.5)
        #expect(ChiefPanelController.overlapShare(panel, NSRect(x: 200, y: 0, width: 10, height: 10)) == 0)
    }
}

@Suite struct ChiefProjectTests {
    private let projects = [
        FleetChiefProject(name: "Aether", path: "/p/Aether"),
        FleetChiefProject(name: "cmux-fleet-canvas", path: "/p/cmux-fleet-canvas"),
        FleetChiefProject(name: "cmux-main-build", path: "/p/cmux-main-build"),
        FleetChiefProject(name: "SomaLoop", path: "/p/SomaLoop"),
    ]

    @Test func matchesNamesCaseInsensitively() {
        #expect(ChiefFleetSnapshot.resolveProject("aether", in: projects).match?.path == "/p/Aether")
        #expect(ChiefFleetSnapshot.resolveProject("soma", in: projects).match?.name == "SomaLoop")
        #expect(ChiefFleetSnapshot.resolveProject("canvas", in: projects).match?.name == "cmux-fleet-canvas")
    }

    @Test func ambiguousNamesReturnTheCandidates() {
        let resolved = ChiefFleetSnapshot.resolveProject("cmux", in: projects)
        #expect(resolved.match == nil)
        #expect(resolved.candidates.map(\.name) == ["cmux-fleet-canvas", "cmux-main-build"])
    }

    @Test func listsSubfoldersOfTheRoots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chief-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["beta", "Alpha", ".hidden"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("file.txt"))
        let found = ChiefFleetSnapshot.projects(roots: [root.path, "/definitely/missing"])
        #expect(found.map(\.name) == ["Alpha", "beta"])
    }

    @Test func projectRootsExpandTildesAndSplitLines() {
        let roots = ChiefSettings.parseRoots("~/LocalDev\n/opt/src, /tmp/x/../y")
        #expect(roots == [NSHomeDirectory() + "/LocalDev", "/opt/src", "/tmp/y"])
    }
}
