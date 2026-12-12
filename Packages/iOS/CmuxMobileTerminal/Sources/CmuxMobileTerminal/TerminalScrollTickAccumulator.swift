/// Turns the native scroll view's per-frame deltas into whole wheel ticks.
///
/// Ghostty on Apple platforms treats a non-precision scroll as wheel ticks and
/// rounds any magnitude below one tick UP to a full tick (`scrollCallback` in
/// ghostty's `Surface.zig`), which then moves three rows or emits wheel events
/// to a TUI. Momentum's slow tail produces a long run of tiny per-frame deltas,
/// so forwarding them as-is turned a light flick into seconds of scrolling.
/// Only whole ticks are handed on; the fraction carries into the next frame.
nonisolated struct TerminalScrollTickAccumulator: Sendable {
    /// The fraction of a tick not yet delivered, with the sign of its direction.
    private(set) var remainder: Double = 0

    /// Adds a delta (in ticks) and returns the whole ticks to deliver now, or 0.
    mutating func add(_ ticks: Double) -> Double {
        let total = remainder + ticks
        let whole = total.rounded(.towardZero)
        remainder = total - whole
        return whole
    }

    /// Drops the carried fraction, e.g. when a new gesture starts.
    mutating func reset() {
        remainder = 0
    }
}
