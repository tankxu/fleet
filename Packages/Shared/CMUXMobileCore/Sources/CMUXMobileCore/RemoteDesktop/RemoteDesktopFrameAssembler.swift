import Foundation

/// A complete access unit put back together from its fragments.
public struct RemoteDesktopAssembledFrame: Sendable, Equatable {
    public var frameNumber: UInt32
    public var isKeyframe: Bool
    public var captureMicros: UInt64
    public var data: Data

    public init(frameNumber: UInt32, isKeyframe: Bool, captureMicros: UInt64, data: Data) {
        self.frameNumber = frameNumber
        self.isKeyframe = isKeyframe
        self.captureMicros = captureMicros
        self.data = data
    }
}

/// The phone's side of the video channel: reorders fragments into frames,
/// finds what is missing, and decides when to give up and ask for a keyframe.
///
/// Frames leave in order. A frame that is still incomplete when a later one
/// is done holds the queue for up to ``Policy/frameDeadline``; after that it is
/// skipped, and since a skipped frame breaks the decoder's reference chain,
/// every later non-key frame is dropped until a keyframe arrives
/// (``needsKeyframe`` turns on so the caller can ask for one).
///
/// Time is passed in as microseconds so the type stays a pure, testable value.
public struct RemoteDesktopFrameAssembler: Sendable {
    public struct Policy: Sendable {
        /// How long a missing fragment may stay missing before an incomplete frame is skipped.
        public var frameDeadlineMicros: UInt64
        /// How long to wait after a gap before NACKing (packets can arrive slightly out of order).
        public var reorderGraceMicros: UInt64
        /// The gap between two NACKs of the same fragment.
        public var nackIntervalMicros: UInt64
        /// The most times one fragment is NACKed.
        public var maximumNackAttempts: Int
        /// The most frames held at once; older ones are dropped beyond this.
        public var maximumPendingFrames: Int

        public init(frameDeadlineMicros: UInt64 = 250_000, reorderGraceMicros: UInt64 = 8_000,
                    nackIntervalMicros: UInt64 = 60_000, maximumNackAttempts: Int = 3, maximumPendingFrames: Int = 120) {
            self.frameDeadlineMicros = frameDeadlineMicros
            self.reorderGraceMicros = reorderGraceMicros
            self.nackIntervalMicros = nackIntervalMicros
            self.maximumNackAttempts = maximumNackAttempts
            self.maximumPendingFrames = maximumPendingFrames
        }
    }

    private struct PendingFrame {
        var fragmentCount: Int?
        var fragments: [UInt16: Data] = [:]
        var isKeyframe = false
        var captureMicros: UInt64 = 0
        /// When the frame first became known (a fragment of it, or of a later frame, arrived).
        var firstSeenMicros: UInt64
        var nacks: [UInt16: (count: Int, lastMicros: UInt64)] = [:]

        var isComplete: Bool {
            guard let fragmentCount else { return false }
            return fragments.count == fragmentCount
        }
    }

    public let policy: Policy
    /// The next frame number to hand out; `nil` until the first keyframe.
    private var nextFrame: UInt32?
    private var pending: [UInt32: PendingFrame] = [:]
    private var highestFrame: UInt32?
    /// True after a skip, until a keyframe is delivered.
    public private(set) var needsKeyframe = true

    // Packet statistics for receiver reports.
    private var highestSequence: UInt64 = 0
    private var receivedSinceReport: UInt32 = 0
    private var lostSinceReport: UInt32 = 0
    private var newestCompletedCapture: (capture: UInt64, at: UInt64)?

    public init(policy: Policy = Policy()) {
        self.policy = policy
    }

    /// Counts one authenticated datagram's sequence for loss statistics.
    public mutating func noteSequence(_ sequence: UInt64) {
        receivedSinceReport &+= 1
        if sequence > highestSequence {
            if highestSequence > 0, sequence > highestSequence + 1 {
                lostSinceReport &+= UInt32(clamping: sequence - highestSequence - 1)
            }
            highestSequence = sequence
        } else if lostSinceReport > 0 {
            // A late arrival fills a gap counted as lost.
            lostSinceReport -= 1
        }
    }

    /// Adds one fragment and returns every frame that is now ready, in order.
    public mutating func ingest(_ fragment: RemoteDesktopVideoFragment, nowMicros: UInt64) -> [RemoteDesktopAssembledFrame] {
        let number = fragment.frameNumber
        if let nextFrame, Self.isBefore(number, nextFrame) {
            return [] // Already delivered or skipped: a late retransmission.
        }
        if nextFrame == nil, !fragment.isKeyframe, pending[number] == nil {
            // Nothing can decode before the first keyframe; ignore until one starts.
            return []
        }
        if let highestFrame {
            if Self.isBefore(highestFrame, number) {
                // Frames between the old highest and this one are known missing now.
                var missing = highestFrame &+ 1
                if number &- highestFrame > UInt32(policy.maximumPendingFrames) {
                    missing = number // A jump this large is trimmed below anyway.
                }
                while missing != number {
                    if pending[missing] == nil { pending[missing] = PendingFrame(firstSeenMicros: nowMicros) }
                    missing &+= 1
                }
                self.highestFrame = number
            }
        } else {
            highestFrame = number
        }
        var frame = pending[number] ?? PendingFrame(firstSeenMicros: nowMicros)
        frame.fragmentCount = Int(fragment.fragmentCount)
        frame.fragments[fragment.fragmentIndex] = fragment.data
        frame.isKeyframe = fragment.isKeyframe
        frame.captureMicros = fragment.captureMicros
        pending[number] = frame
        if nextFrame == nil, fragment.isKeyframe {
            nextFrame = number
            pending = pending.filter { !Self.isBefore($0.key, number) }
        }
        trimPending()
        return drain(nowMicros: nowMicros)
    }

    /// Skips frames whose deadline passed and returns frames that became ready.
    public mutating func expire(nowMicros: UInt64) -> [RemoteDesktopAssembledFrame] {
        drain(nowMicros: nowMicros)
    }

    /// The fragments worth NACKing now. Marks them as asked.
    public mutating func takeNacks(nowMicros: UInt64) -> [RemoteDesktopNack] {
        guard let nextFrame, let highestFrame else { return [] }
        var nacks: [RemoteDesktopNack] = []
        var number = nextFrame
        while !Self.isBefore(highestFrame, number), nacks.count < RemoteDesktopReceiverReport.maximumNackCount {
            defer { number &+= 1 }
            guard var frame = pending[number], !frame.isComplete,
                  nowMicros >= frame.firstSeenMicros + policy.reorderGraceMicros else { continue }
            let wanted: [UInt16]
            if let count = frame.fragmentCount {
                wanted = (0..<UInt16(count)).filter { frame.fragments[$0] == nil }
            } else {
                wanted = [RemoteDesktopNack.wholeFrame]
            }
            for index in wanted where nacks.count < RemoteDesktopReceiverReport.maximumNackCount {
                let previous = frame.nacks[index]
                if let previous {
                    guard previous.count < policy.maximumNackAttempts,
                          nowMicros >= previous.lastMicros + policy.nackIntervalMicros else { continue }
                }
                frame.nacks[index] = ((previous?.count ?? 0) + 1, nowMicros)
                nacks.append(RemoteDesktopNack(frameNumber: number, fragmentIndex: index))
            }
            pending[number] = frame
        }
        return nacks
    }

    /// Builds the next receiver report and resets the per-report counters.
    public mutating func takeReport(nowMicros: UInt64, nacks: [RemoteDesktopNack]) -> RemoteDesktopReceiverReport {
        let echo = newestCompletedCapture
        let report = RemoteDesktopReceiverReport(
            receivedPackets: receivedSinceReport,
            lostPackets: lostSinceReport,
            echoCaptureMicros: echo?.capture ?? 0,
            holdMicros: echo.map { UInt32(clamping: nowMicros &- $0.at) } ?? 0,
            nacks: nacks
        )
        receivedSinceReport = 0
        lostSinceReport = 0
        return report
    }

    /// Forgets everything (a new stream, or the decoder was reset): waits for a keyframe again.
    public mutating func reset() {
        nextFrame = nil
        pending = [:]
        highestFrame = nil
        needsKeyframe = true
    }

    private mutating func drain(nowMicros: UInt64) -> [RemoteDesktopAssembledFrame] {
        guard var next = nextFrame else { return [] }
        var ready: [RemoteDesktopAssembledFrame] = []
        while let highestFrame, !Self.isBefore(highestFrame, next) {
            if let frame = pending[next], frame.isComplete {
                pending[next] = nil
                let current = next
                next &+= 1
                if needsKeyframe, !frame.isKeyframe { continue }
                if frame.isKeyframe { needsKeyframe = false }
                let count = frame.fragmentCount ?? 0
                var data = Data()
                for index in 0..<count { data.append(frame.fragments[UInt16(index)] ?? Data()) }
                newestCompletedCapture = (frame.captureMicros, nowMicros)
                ready.append(RemoteDesktopAssembledFrame(
                    frameNumber: current, isKeyframe: frame.isKeyframe, captureMicros: frame.captureMicros, data: data
                ))
                continue
            }
            if pending[next] == nil { pending[next] = PendingFrame(firstSeenMicros: nowMicros) }
            let firstSeen = pending[next]?.firstSeenMicros ?? nowMicros
            guard nowMicros >= firstSeen + policy.frameDeadlineMicros else { break }
            // Give up on this frame: the chain is broken until a keyframe.
            pending[next] = nil
            next &+= 1
            needsKeyframe = true
        }
        nextFrame = next
        return ready
    }

    private mutating func trimPending() {
        guard pending.count > policy.maximumPendingFrames, let highestFrame else { return }
        let floor = highestFrame &- UInt32(policy.maximumPendingFrames)
        pending = pending.filter { !Self.isBefore($0.key, floor) }
        if let next = nextFrame, Self.isBefore(next, floor) {
            nextFrame = floor
            needsKeyframe = true
        }
    }

    /// Serial-number order for wrapping 32-bit frame numbers.
    static func isBefore(_ a: UInt32, _ b: UInt32) -> Bool {
        a != b && (b &- a) < 0x8000_0000
    }
}
