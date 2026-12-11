import Testing

@testable import CmuxMobileTerminal

@Suite("Terminal scroll tick accumulator")
struct TerminalScrollTickAccumulatorTests {
    @Test("a momentum tail of tiny deltas delivers only the ticks it adds up to")
    func momentumTail() {
        var ticks = TerminalScrollTickAccumulator()
        // 60 frames of 0.05 ticks: 3 ticks in total. Forwarded one by one,
        // Ghostty would have rounded each up to a full tick: 60 ticks.
        var delivered: [Double] = []
        for _ in 0..<60 {
            let whole = ticks.add(0.05)
            if whole != 0 { delivered.append(whole) }
        }
        #expect(delivered.reduce(0, +) == 3)
        #expect(delivered.allSatisfy { $0 == 1 })
    }

    @Test("only whole ticks are delivered and the fraction carries over")
    func carriesFraction() {
        var ticks = TerminalScrollTickAccumulator()
        #expect(ticks.add(0.4) == 0)
        #expect(ticks.add(0.4) == 0)
        #expect(ticks.add(0.4) == 1)
        #expect(abs(ticks.remainder - 0.2) < 1e-9)
        #expect(ticks.add(-2.5) == -2)
        #expect(abs(ticks.remainder - -0.3) < 1e-9)
    }

    @Test("reversing direction cancels the carried fraction first")
    func reversal() {
        var ticks = TerminalScrollTickAccumulator()
        #expect(ticks.add(0.7) == 0)
        #expect(ticks.add(-0.7) == 0)
        #expect(ticks.remainder == 0)
    }

    @Test("reset drops the carried fraction")
    func reset() {
        var ticks = TerminalScrollTickAccumulator()
        _ = ticks.add(0.9)
        ticks.reset()
        #expect(ticks.add(0.2) == 0)
        #expect(abs(ticks.remainder - 0.2) < 1e-9)
    }
}
