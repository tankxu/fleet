public import CMUXMobileCore
public import Foundation

/// The phone's end of the UDP video channel: says hello, reassembles frames,
/// reports loss and delay, NACKs missing fragments and asks for keyframes.
public actor RemoteDesktopVideoReceiver {
    public enum Event: Sendable {
        case frame(RemoteDesktopAssembledFrame)
        /// The Mac said goodbye or the path died.
        case closed
    }

    /// Frames ready for the decoder, in order.
    public nonisolated let events: AsyncStream<Event>
    private let eventContinuation: AsyncStream<Event>.Continuation

    private let channel: any RemoteDesktopDatagramChannel
    private let cipher: RemoteDesktopDatagramCipher
    private let sessionTag: UInt32
    private let token: Data
    private var assembler = RemoteDesktopFrameAssembler()
    private var replayWindow = RemoteDesktopReplayWindow()
    private var sendSequence: UInt64 = 0
    private var helloAcked = false
    private var lastKeyframeRequestMicros: UInt64 = 0
    private var lastHeardMicros: UInt64 = 0
    private var tasks: [Task<Void, Never>] = []

    public init?(channel: any RemoteDesktopDatagramChannel, reply: RemoteDesktopStartReply) {
        guard let key = Data(base64Encoded: reply.keyBase64),
              let cipher = RemoteDesktopDatagramCipher(keyData: key),
              let token = Data(base64Encoded: reply.tokenBase64), token.count == 16 else { return nil }
        self.channel = channel
        self.cipher = cipher
        self.token = token
        sessionTag = reply.sessionTag
        // Unbounded: dropping a frame here would break the decoder's reference chain.
        let pair = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
        events = pair.stream
        eventContinuation = pair.continuation
    }

    static func nowMicros() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1000
    }

    /// Opens the channel: repeats the hello until the Mac answers.
    ///
    /// - Returns: Whether the Mac answered within `timeout`.
    public func connect(timeout: Duration = .seconds(2)) async -> Bool {
        tasks.append(Task { await self.receiveLoop() })
        let deadline = ContinuousClock.now + timeout
        while !helloAcked, ContinuousClock.now < deadline {
            send(.hello, body: token)
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard helloAcked else { return false }
        tasks.append(Task { await self.maintenanceLoop() })
        return true
    }

    /// Asks the Mac for a keyframe (the decoder failed or the app came back).
    public func requestKeyframe() {
        lastKeyframeRequestMicros = Self.nowMicros()
        send(.keyframeRequest, body: Data())
    }

    /// Re-announces this phone after a network change, resyncing with a keyframe.
    public func rejoin() {
        assembler.reset()
        send(.hello, body: token)
    }

    public func close() {
        send(.bye, body: Data())
        tasks.forEach { $0.cancel() }
        tasks = []
        channel.close()
        eventContinuation.finish()
    }

    // MARK: Loops

    private func receiveLoop() async {
        for await bytes in channel.incoming {
            handle(bytes)
        }
        eventContinuation.yield(.closed)
    }

    /// Every 20 ms: give up on stale frames, NACK, report; keepalive each second.
    private func maintenanceLoop() async {
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
            tick += 1
            let now = Self.nowMicros()
            deliver(assembler.expire(nowMicros: now))
            let nacks = assembler.takeNacks(nowMicros: now)
            // Reports every 100 ms, sooner when there is something to repair.
            if !nacks.isEmpty || tick % 5 == 0 {
                let report = assembler.takeReport(nowMicros: now, nacks: nacks)
                send(.report, body: report.encoded)
            }
            if assembler.needsKeyframe, now > lastKeyframeRequestMicros + 500_000 {
                requestKeyframe()
            }
            if tick % 50 == 0 {
                send(.keepalive, body: Data())
            }
            if lastHeardMicros > 0, now > lastHeardMicros + 10_000_000 {
                eventContinuation.yield(.closed)
                return
            }
        }
    }

    private func handle(_ bytes: Data) {
        guard let datagram = try? cipher.open(bytes, direction: .macToPhone),
              datagram.sessionTag == sessionTag, replayWindow.accept(datagram.sequence) else { return }
        let now = Self.nowMicros()
        lastHeardMicros = now
        assembler.noteSequence(datagram.sequence)
        switch datagram.kind {
        case .helloAck:
            helloAcked = true
        case .video:
            guard let fragment = RemoteDesktopVideoFragment(decoding: datagram.body) else { return }
            deliver(assembler.ingest(fragment, nowMicros: now))
        case .bye:
            eventContinuation.yield(.closed)
        case .hello, .report, .keyframeRequest, .keepalive:
            break
        }
    }

    private func deliver(_ frames: [RemoteDesktopAssembledFrame]) {
        for frame in frames { eventContinuation.yield(.frame(frame)) }
    }

    private func send(_ kind: RemoteDesktopDatagram.Kind, body: Data) {
        sendSequence += 1
        let datagram = RemoteDesktopDatagram(kind: kind, sessionTag: sessionTag, sequence: sendSequence, body: body)
        guard let bytes = try? cipher.seal(datagram, direction: .phoneToMac) else { return }
        channel.send(bytes)
    }
}
