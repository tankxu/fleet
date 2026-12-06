import Foundation
import Testing
@testable import CMUXMobileCore

@Suite struct ChiefMobileTranscriptTests {
    private func row(_ id: String, _ kind: String = "chief", text: String? = nil, status: String? = nil) -> ChiefMobileEntry {
        ChiefMobileEntry(id: id, kind: kind, date: Date(timeIntervalSince1970: 1_000), text: text ?? id, status: status)
    }

    private func change(from previous: [ChiefMobileEntry], to current: [ChiefMobileEntry], revision: Int,
                        maximumSuffix: Int = 40) -> ChiefMobileChange {
        ChiefMobileChange.between(previous: previous, current: current, revision: revision,
                                  isRunning: false, draft: "", maximumSuffix: maximumSuffix)
    }

    @Test func appendedRowsAreSentAsASuffixAfterTheLastSharedRow() {
        let before = [row("a"), row("b")]
        let after = before + [row("c")]
        let delta = change(from: before, to: after, revision: 2)
        #expect(delta.afterID == "b")
        #expect(delta.entries.map(\.id) == ["c"])
        #expect(!delta.resync)
    }

    @Test func aStatusUpdateResendsFromTheChangedRow() {
        let before = [row("a"), row("t", "tool", status: "running"), row("c")]
        var after = before
        after[1].status = "done"
        let delta = change(from: before, to: after, revision: 2)
        #expect(delta.afterID == "a")
        #expect(delta.entries.map(\.id) == ["t", "c"])
    }

    @Test func aDraftOnlyChangeCarriesNoRows() {
        let rows = [row("a")]
        let delta = ChiefMobileChange.between(previous: rows, current: rows, revision: 3, isRunning: true, draft: "Hel")
        #expect(delta.afterID == "a")
        #expect(delta.entries.isEmpty)
        #expect(delta.draft == "Hel")
    }

    @Test func aClearedChatReplacesEverything() {
        let delta = change(from: [row("a"), row("b")], to: [], revision: 4)
        #expect(delta.afterID == nil)
        #expect(delta.entries.isEmpty)
        #expect(!delta.resync)
    }

    @Test func aLongSuffixAsksForASnapshot() {
        let before = (0..<5).map { row("r\($0)") }
        let after = (5..<20).map { row("r\($0)") }
        let delta = change(from: before, to: after, revision: 5, maximumSuffix: 10)
        #expect(delta.resync)
        #expect(delta.entries.isEmpty)
    }

    @Test func foldingChangesReproducesTheMacRows() {
        var macRows = [row("a"), row("b")]
        var transcript = ChiefMobileTranscript()
        transcript.apply(ChiefMobileSnapshot(revision: 1, isRunning: false, draft: "", entries: macRows, hasEarlier: false))

        var sent = macRows
        macRows.append(row("t", "tool", status: "running"))
        macRows.append(row("c"))
        #expect(transcript.apply(change(from: sent, to: macRows, revision: 2)) == .applied)
        sent = macRows

        macRows[2].status = "done"
        macRows.removeLast()
        #expect(transcript.apply(change(from: sent, to: macRows, revision: 3)) == .applied)
        #expect(transcript.entries == macRows)
        #expect(transcript.revision == 3)
    }

    @Test func staleAndUnanchoredChangesAreRefused() {
        var transcript = ChiefMobileTranscript()
        #expect(transcript.apply(ChiefMobileChange(revision: 1, isRunning: false, draft: "", afterID: nil, entries: [])) == .needsSnapshot)

        transcript.apply(ChiefMobileSnapshot(revision: 5, isRunning: false, draft: "", entries: [row("a")], hasEarlier: false))
        #expect(transcript.apply(ChiefMobileChange(revision: 5, isRunning: true, draft: "", afterID: "a", entries: [])) == .stale)
        #expect(!transcript.isRunning)
        #expect(transcript.apply(ChiefMobileChange(revision: 6, isRunning: false, draft: "", afterID: "zzz", entries: [row("b")])) == .needsSnapshot)
        #expect(transcript.apply(ChiefMobileChange(revision: 7, isRunning: false, draft: "", afterID: nil, entries: [], resync: true)) == .needsSnapshot)
        #expect(transcript.entries.map(\.id) == ["a"])
    }

    @Test func anOlderSnapshotDoesNotRewindNewerState() {
        var transcript = ChiefMobileTranscript()
        transcript.apply(ChiefMobileSnapshot(revision: 5, isRunning: false, draft: "", entries: [row("a")], hasEarlier: false))
        transcript.apply(ChiefMobileChange(revision: 6, isRunning: false, draft: "", afterID: "a", entries: [row("b")]))
        transcript.apply(ChiefMobileSnapshot(revision: 5, isRunning: false, draft: "", entries: [row("a")], hasEarlier: false))
        #expect(transcript.entries.map(\.id) == ["a", "b"])
    }

    /// A relaunched Mac counts revisions from zero: its changes are stale to
    /// the phone, and the snapshot pulled after one must still land.
    @Test func aRelaunchedMacsLowerRevisionsRecoverThroughTheNextSnapshot() {
        var transcript = ChiefMobileTranscript()
        transcript.apply(ChiefMobileSnapshot(revision: 40, isRunning: false, draft: "", entries: [row("a")], hasEarlier: false))
        let restarted = ChiefMobileChange(revision: 2, isRunning: false, draft: "", afterID: "a", entries: [row("b")])
        #expect(transcript.apply(restarted) == .stale)
        transcript.apply(ChiefMobileSnapshot(revision: 2, isRunning: false, draft: "", entries: [row("a"), row("b")], hasEarlier: false))
        #expect(transcript.entries.map(\.id) == ["a", "b"])
        #expect(transcript.revision == 2)
        #expect(transcript.apply(ChiefMobileChange(revision: 3, isRunning: false, draft: "", afterID: "b", entries: [row("c")])) == .applied)
        #expect(transcript.entries.map(\.id) == ["a", "b", "c"])
    }

    @Test func wireRoundTripUsesSnakeCaseKeys() throws {
        let wire = ChiefMobileWire()
        let change = ChiefMobileChange(revision: 2, isRunning: true, draft: "x", afterID: "a",
                                       entries: [ChiefMobileEntry(id: "b", kind: "event", date: Date(timeIntervalSince1970: 12),
                                                                  text: "done", workspaceID: "W")])
        let object = try #require(try wire.jsonObject(change) as? [String: Any])
        #expect(object["after_id"] as? String == "a")
        #expect(object["is_running"] as? Bool == true)
        let entry = try #require((object["entries"] as? [[String: Any]])?.first)
        #expect(entry["workspace_id"] as? String == "W")
        #expect(entry["date"] as? Double == 12)
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try wire.decode(ChiefMobileChange.self, from: data) == change)
    }
}
