import Foundation
import Testing
@testable import CmuxTwins

@Suite struct TwinRegistryStoreTests {
    @Test func savedRegistryIsOwnerOnlyInPrivateDirectory() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let file = temp.url.appendingPathComponent("fleet/twins.json")
        let store = TwinRegistryStore(fileURL: file)
        try await store.save(TwinRegistry(twins: [.sample()]))
        #expect(try temp.mode(of: file.path) == 0o600)
        #expect(try temp.mode(of: file.deletingLastPathComponent().path) == 0o700)
        #expect(try await store.load() == TwinRegistry(twins: [.sample()]))
    }

    @Test func loadRefusesGroupOrOtherReadableFile() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let file = temp.url.appendingPathComponent("twins.json")
        let store = TwinRegistryStore(fileURL: file)
        try await store.save(TwinRegistry(twins: [.sample()]))
        chmod(file.path, 0o644)
        await #expect(throws: TwinRegistryError.permissionsTooOpen(0o644)) { try await store.load() }
    }

    @Test func loadRefusesSymlink() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let real = temp.url.appendingPathComponent("elsewhere.json")
        try Data(#"{"twins":[]}"#.utf8).write(to: real)
        chmod(real.path, 0o600)
        let link = temp.url.appendingPathComponent("twins.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        await #expect(throws: TwinRegistryError.notRegularFile) { try await TwinRegistryStore(fileURL: link).load() }
    }

    @Test func missingFileIsEmptyRegistry() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        #expect(try await TwinRegistryStore(fileURL: temp.url.appendingPathComponent("none.json")).load().twins.isEmpty)
    }

    @Test func saveReplacesAtomicallyAndLeavesNoTempFiles() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let file = temp.url.appendingPathComponent("twins.json")
        let store = TwinRegistryStore(fileURL: file)
        try await store.save(TwinRegistry(twins: [.sample(id: "one")]))
        let firstInode = try (FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)?.intValue
        try await store.save(TwinRegistry(twins: [.sample(id: "two")]))
        let secondInode = try (FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)?.intValue
        // rename(2) swaps in a new inode instead of rewriting the old file in place.
        #expect(firstInode != secondInode)
        #expect(try temp.contents() == ["twins.json"])
        #expect(try await store.load().twins.map(\.id) == ["two"])
        #expect(try temp.mode(of: file.path) == 0o600)
    }

    @Test func invalidEntryIsRejectedBeforeAnythingIsWritten() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let file = temp.url.appendingPathComponent("twins.json")
        let store = TwinRegistryStore(fileURL: file)
        try await store.save(TwinRegistry(twins: [.sample()]))
        let before = try Data(contentsOf: file)
        var bad = TwinRegistryEntry.sample(id: "bad")
        bad.nodeBin = "node"
        await #expect(throws: TwinRegistryError.invalidEntry("bad")) { try await store.save(TwinRegistry(twins: [bad])) }
        #expect(try Data(contentsOf: file) == before)
        #expect(try temp.contents() == ["twins.json"])
    }

    @Test(arguments: ["land.levelup.work-twin-demo", "a.b-c"])
    func acceptsLabels(_ label: String) {
        #expect(TwinRegistryEntry.isValidLabel(label))
    }

    @Test(arguments: ["land_levelup", "", "a b", "x/y", String(repeating: "a", count: 101)])
    func rejectsLabels(_ label: String) {
        #expect(!TwinRegistryEntry.isValidLabel(label))
    }

    @Test func releaseAndDevBuildsUseSeparateLocations() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let release = TwinAdminLocation(bundleIdentifier: "com.tankxu.fleet", homeDirectory: home)
        #expect(release.registryURL.path == "/Users/someone/.config/fleet/twins.json")
        #expect(release.keychainService(twinID: "work-twin") == "fleet.twin.work-twin")
        let tagged = TwinAdminLocation(bundleIdentifier: "com.cmuxterm.app.debug.twin.admin", homeDirectory: home)
        #expect(tagged.registryURL.path == "/Users/someone/.config/fleet-dev/com.cmuxterm.app.debug.twin.admin/twins.json")
        #expect(tagged.keychainService(twinID: "work-twin") != "fleet.twin.work-twin")
        #expect(!tagged.isRelease)
    }
}
