import Foundation

/// The Mac's bitrate decision for one stream, fed by the phone's receiver reports.
///
/// Delay-based, like WebRTC's congestion control in spirit but much smaller:
/// the round trip measured from echoed capture times is compared with the
/// lowest round trip seen recently. Queueing shows up as a rising round trip
/// before packets are lost, so the controller backs off on queueing or loss
/// and creeps up while the path is clean.
public struct RemoteDesktopRateController: Sendable {
    public struct Policy: Sendable {
        public var minimumBitsPerSecond: Int
        public var maximumBitsPerSecond: Int
        public var startBitsPerSecond: Int
        /// Queueing delay above the baseline that counts as congestion.
        public var congestionDelayMicros: UInt64
        /// Queueing delay under which the controller may increase.
        public var clearDelayMicros: UInt64
        /// Loss fraction that counts as congestion.
        public var congestionLoss: Double
        public var decreaseFactor: Double
        public var increaseFactor: Double
        /// The least time between two changes in the same direction.
        public var decreaseHoldMicros: UInt64
        public var increaseHoldMicros: UInt64
        /// How long a baseline sample is remembered.
        public var baselineWindowMicros: UInt64

        public init(minimumBitsPerSecond: Int = 1_000_000, maximumBitsPerSecond: Int = 30_000_000,
                    startBitsPerSecond: Int = 8_000_000, congestionDelayMicros: UInt64 = 40_000,
                    clearDelayMicros: UInt64 = 15_000, congestionLoss: Double = 0.08,
                    decreaseFactor: Double = 0.75, increaseFactor: Double = 1.06,
                    decreaseHoldMicros: UInt64 = 300_000, increaseHoldMicros: UInt64 = 250_000,
                    baselineWindowMicros: UInt64 = 10_000_000) {
            self.minimumBitsPerSecond = minimumBitsPerSecond
            self.maximumBitsPerSecond = maximumBitsPerSecond
            self.startBitsPerSecond = startBitsPerSecond
            self.congestionDelayMicros = congestionDelayMicros
            self.clearDelayMicros = clearDelayMicros
            self.congestionLoss = congestionLoss
            self.decreaseFactor = decreaseFactor
            self.increaseFactor = increaseFactor
            self.decreaseHoldMicros = decreaseHoldMicros
            self.increaseHoldMicros = increaseHoldMicros
            self.baselineWindowMicros = baselineWindowMicros
        }
    }

    public let policy: Policy
    public private(set) var bitsPerSecond: Int
    private var baseline: [(at: UInt64, rtt: UInt64)] = []
    private var lastChangeMicros: UInt64 = 0

    public init(policy: Policy = Policy()) {
        self.policy = policy
        bitsPerSecond = policy.startBitsPerSecond
    }

    /// The newest round trip sample, for diagnostics.
    public private(set) var lastRoundTripMicros: UInt64?

    /// Takes one report and returns the new bitrate when it changed.
    ///
    /// - Parameters:
    ///   - report: The phone's report.
    ///   - nowMicros: The Mac's clock, in the same base as the capture times it sent.
    public mutating func update(with report: RemoteDesktopReceiverReport, nowMicros: UInt64) -> Int? {
        var queueing: UInt64?
        if report.echoCaptureMicros > 0, nowMicros > report.echoCaptureMicros {
            let raw = nowMicros - report.echoCaptureMicros
            let rtt = raw > UInt64(report.holdMicros) ? raw - UInt64(report.holdMicros) : 0
            lastRoundTripMicros = rtt
            baseline.append((nowMicros, rtt))
            baseline.removeAll { nowMicros > $0.at + policy.baselineWindowMicros }
            let floor = baseline.map { $0.rtt }.min() ?? rtt
            queueing = rtt - floor
        }
        let total = Double(report.receivedPackets) + Double(report.lostPackets)
        let loss = total > 0 ? Double(report.lostPackets) / total : 0

        let congested = loss >= policy.congestionLoss || (queueing ?? 0) >= policy.congestionDelayMicros
        let clear = loss < policy.congestionLoss / 4 && (queueing ?? 0) <= policy.clearDelayMicros
        let previous = bitsPerSecond
        if congested, nowMicros >= lastChangeMicros + policy.decreaseHoldMicros {
            bitsPerSecond = max(policy.minimumBitsPerSecond, Int(Double(bitsPerSecond) * policy.decreaseFactor))
        } else if clear, total > 0, nowMicros >= lastChangeMicros + policy.increaseHoldMicros {
            bitsPerSecond = min(policy.maximumBitsPerSecond, Int(Double(bitsPerSecond) * policy.increaseFactor))
        }
        guard bitsPerSecond != previous else { return nil }
        lastChangeMicros = nowMicros
        return bitsPerSecond
    }
}
