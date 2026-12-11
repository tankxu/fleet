import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor
@Suite("Fleet canvas layout tree decode cache")
struct FleetCanvasLayoutTreeDecodeCacheTests {
    private final class DecodeCounter {
        var count = 0
    }

    private let first = FleetCanvasLayoutNode.workspace(UUID())
    private let second = FleetCanvasLayoutNode.workspace(UUID())

    private func makeCache(counter: DecodeCounter) -> FleetCanvasLayoutTreeDecodeCache {
        FleetCanvasLayoutTreeDecodeCache { raw in
            counter.count += 1
            return FleetCanvasLayoutTreeStore.tree(in: raw)
        }
    }

    @Test("Repeated passes over one stored string decode once")
    func unchangedStringDecodesOnce() {
        let counter = DecodeCounter()
        let cache = makeCache(counter: counter)
        let raw = FleetCanvasLayoutTreeStore.encode(first)

        for _ in 0..<5 {
            #expect(cache.tree(in: raw) == first)
        }

        #expect(counter.count == 1)
    }

    @Test("A changed stored string is decoded rather than served stale")
    func changedStringDecodesAgain() {
        let counter = DecodeCounter()
        let cache = makeCache(counter: counter)

        #expect(cache.tree(in: FleetCanvasLayoutTreeStore.encode(first)) == first)
        #expect(cache.tree(in: FleetCanvasLayoutTreeStore.encode(second)) == second)

        #expect(counter.count == 2)
    }

    @Test("An unreadable stored string is remembered as no tree")
    func unreadableStringIsCached() {
        let counter = DecodeCounter()
        let cache = makeCache(counter: counter)

        #expect(cache.tree(in: "not json") == nil)
        #expect(cache.tree(in: "not json") == nil)

        #expect(counter.count == 1)
    }
}
