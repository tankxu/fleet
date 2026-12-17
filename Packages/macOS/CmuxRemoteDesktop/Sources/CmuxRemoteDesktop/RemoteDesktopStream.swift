import CMUXMobileCore
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Network

/// One phone viewing one display: capture → encode → send, plus the phone's
/// input and feedback. Every piece of state lives on `queue`.
final class RemoteDesktopStream {
    enum Transport {
        /// Started, waiting for the phone's UDP hello or a switch to events.
        case waiting
        case udp(NWConnection)
        case events
    }

    let sessionID: String
    let sessionTag: UInt32
    let desktopID: String
    let connectionID: UUID
    let displayID: CGDirectDisplayID
    let token: Data
    let keyData: Data
    let width: Int
    let height: Int

    /// Pushes an RPC event to the phone's connection; returns whether it was admitted.
    var sendEvent: ((String, [String: Any]) async -> Bool)?
    /// Called once, on `queue`, when the stream ends by itself.
    var onEnded: ((String) -> Void)?

    private let queue: DispatchQueue
    private let framesPerSecond: Int
    private let cipher: RemoteDesktopDatagramCipher
    private let capturer: RemoteDesktopCapturer
    private let injector: RemoteDesktopInputInjector
    private var encoder: RemoteDesktopEncoder?
    private var transport: Transport = .waiting
    private var replayWindow = RemoteDesktopReplayWindow()
    private var sendSequence: UInt64 = 0
    private var frameNumber: UInt32 = 0
    private var forceKeyframe = true
    private var lastPicture: (buffer: CVPixelBuffer, time: CMTime)?
    private var rateController = RemoteDesktopRateController()
    /// Recently sent frames, for NACK repairs.
    private var sentFrames: [UInt32: [RemoteDesktopVideoFragment]] = [:]
    private var sentOrder: [UInt32] = []
    /// Event-mode flow control: frames pushed but not acked yet.
    private var unackedEventFrames = 0
    private var lastHeardMicros: UInt64 = 0
    private var lastSentMicros: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var isStopped = false

    private static let retainedFrameCount = 120
    private static let maximumUnackedEventFrames = 2
    private static let silenceTimeoutMicros: UInt64 = 30_000_000

    init(sessionID: String, sessionTag: UInt32, desktopID: String, connectionID: UUID, displayID: CGDirectDisplayID,
         width: Int, height: Int, framesPerSecond: Int) {
        self.sessionID = sessionID
        self.sessionTag = sessionTag
        self.desktopID = desktopID
        self.connectionID = connectionID
        self.displayID = displayID
        self.width = width
        self.height = height
        self.framesPerSecond = framesPerSecond
        token = RemoteDesktopDatagramCipher.makeKeyData().prefix(16)
        keyData = RemoteDesktopDatagramCipher.makeKeyData()
        // A 32-byte key always makes a cipher.
        cipher = RemoteDesktopDatagramCipher(keyData: keyData)!
        queue = DispatchQueue(label: "dev.fleet.remote-desktop.stream", qos: .userInteractive)
        capturer = RemoteDesktopCapturer(queue: queue)
        injector = RemoteDesktopInputInjector(displayID: displayID)
    }

    static func nowMicros() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1000
    }

    func start() async throws {
        let encoder = try RemoteDesktopEncoder(
            width: width, height: height, framesPerSecond: framesPerSecond,
            bitsPerSecond: rateController.bitsPerSecond
        ) { [weak self] frame in
            guard let self else { return }
            self.queue.async { self.send(frame) }
        }
        queue.sync {
            self.encoder = encoder
            self.lastHeardMicros = Self.nowMicros()
        }
        capturer.onFrame = { [weak self] buffer, time in
            self?.captured(buffer, time: time)
        }
        capturer.onStop = { [weak self] _ in
            self?.end(reason: "capture_failed")
        }
        try await capturer.start(displayID: displayID, width: width, height: height, framesPerSecond: framesPerSecond)
        queue.async { self.startTimer() }
    }

    /// The last captured picture as a small JPEG, for the phone's desktop card.
    /// Calls `completion` on the stream's queue (`nil` when nothing was captured).
    func thumbnail(maxWidth: CGFloat = 640, completion: @escaping (Data?) -> Void) {
        queue.async {
            guard let buffer = self.lastPicture?.buffer else {
                completion(nil)
                return
            }
            var image = CIImage(cvPixelBuffer: buffer)
            let scale = min(1, maxWidth / max(image.extent.width, 1))
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let context = CIContext(options: [.useSoftwareRenderer: false])
            let data = context.jpegRepresentation(
                of: image,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.6]
            )
            completion(data)
        }
    }

    /// Stops everything; safe to call more than once.
    func stop() {
        queue.async { self.tearDown(sendBye: true) }
    }

    // MARK: Phone → Mac

    /// A datagram for this stream's tag arrived (on the UDP endpoint's queue).
    func receive(_ bytes: Data, from connection: NWConnection) {
        queue.async { self.handle(bytes, from: connection) }
    }

    func inject(_ events: [RemoteDesktopInputEvent]) {
        queue.async {
            guard !self.isStopped else { return }
            self.lastHeardMicros = Self.nowMicros()
            events.forEach(self.injector.inject)
        }
    }

    func requestKeyframe() {
        queue.async { self.keyframeNow() }
    }

    /// UDP did not connect from the phone: carry video as RPC events instead.
    func useEvents() {
        queue.async {
            guard !self.isStopped else { return }
            self.transport = .events
            self.unackedEventFrames = 0
            self.keyframeNow()
        }
    }

    func ackEventFrame(_ frame: UInt32) {
        queue.async {
            self.lastHeardMicros = Self.nowMicros()
            self.unackedEventFrames = max(0, self.unackedEventFrames - 1)
        }
    }

    private func handle(_ bytes: Data, from connection: NWConnection) {
        guard !isStopped, let datagram = try? cipher.open(bytes, direction: .phoneToMac),
              datagram.sessionTag == sessionTag, replayWindow.accept(datagram.sequence) else { return }
        lastHeardMicros = Self.nowMicros()
        // An authenticated datagram from a new address means the phone's path
        // changed (Wi-Fi to cellular, a new Tailscale route): follow it.
        if case let .udp(current) = transport, current !== connection {
            transport = .udp(connection)
        }
        switch datagram.kind {
        case .hello:
            guard datagram.body == token else { return }
            // The phone says hello when it (re)joins: answer and resync with a keyframe.
            transport = .udp(connection)
            sendDatagram(.helloAck, body: Data())
            keyframeNow()
        case .report:
            guard case .udp = transport, let report = RemoteDesktopReceiverReport(decoding: datagram.body) else { return }
            if let bitrate = rateController.update(with: report, nowMicros: Self.nowMicros()) {
                encoder?.setBitrate(bitrate)
            }
            repair(report.nacks)
        case .keyframeRequest:
            keyframeNow()
        case .keepalive:
            break
        case .bye:
            end(reason: "phone_left")
        case .helloAck, .video:
            break
        }
    }

    private func repair(_ nacks: [RemoteDesktopNack]) {
        var needsKeyframe = false
        for nack in nacks {
            guard let fragments = sentFrames[nack.frameNumber] else {
                needsKeyframe = true
                continue
            }
            if nack.fragmentIndex == RemoteDesktopNack.wholeFrame {
                fragments.forEach { sendDatagram(.video, body: $0.encoded) }
            } else if Int(nack.fragmentIndex) < fragments.count {
                sendDatagram(.video, body: fragments[Int(nack.fragmentIndex)].encoded)
            }
        }
        if needsKeyframe { keyframeNow() }
    }

    // MARK: Mac → phone

    private func captured(_ buffer: CVPixelBuffer, time: CMTime) {
        guard !isStopped, let encoder else { return }
        lastPicture = (buffer, time)
        switch transport {
        case .waiting:
            return
        case .events:
            // Skip whole pictures (before encoding, so the decoder's chain stays
            // intact) while the phone has not caught up.
            guard unackedEventFrames < Self.maximumUnackedEventFrames else { return }
        case .udp:
            break
        }
        let force = forceKeyframe
        forceKeyframe = false
        encoder.encode(buffer, presentationTime: time, captureMicros: Self.nowMicros(), forceKeyframe: force)
    }

    private func keyframeNow() {
        guard !isStopped else { return }
        forceKeyframe = true
        // An unchanged screen sends no new pictures: re-encode the last one.
        guard let lastPicture else { return }
        if case .waiting = transport { return }
        let time = CMTimeAdd(lastPicture.time, CMTime(value: 1, timescale: 600))
        self.lastPicture = (lastPicture.buffer, time)
        captured(lastPicture.buffer, time: time)
    }

    private func send(_ frame: RemoteDesktopEncodedFrame) {
        guard !isStopped else { return }
        let number = frameNumber
        frameNumber &+= 1
        switch transport {
        case .waiting:
            return
        case .events:
            unackedEventFrames += 1
            let event = RemoteDesktopFrameEvent(
                sessionID: sessionID, frameNumber: number, isKeyframe: frame.isKeyframe,
                captureMicros: frame.captureMicros, dataBase64: frame.accessUnit.base64EncodedString()
            )
            guard let payload = try? RemoteDesktopMobileWire().jsonObject(event) as? [String: Any],
                  let sendEvent else { return }
            Task {
                let delivered = await sendEvent(RemoteDesktopMobileWire.frameTopic, payload)
                if !delivered {
                    self.queue.async {
                        self.unackedEventFrames = max(0, self.unackedEventFrames - 1)
                        self.forceKeyframe = true
                    }
                }
            }
        case .udp:
            let fragments = RemoteDesktopVideoFragment.fragments(
                of: frame.accessUnit, frameNumber: number, isKeyframe: frame.isKeyframe,
                captureMicros: frame.captureMicros
            )
            remember(fragments, frameNumber: number)
            pace(fragments)
        }
    }

    /// Spreads a large frame over a few milliseconds instead of one burst.
    private func pace(_ fragments: [RemoteDesktopVideoFragment]) {
        let batch = 24
        for start in stride(from: 0, to: fragments.count, by: batch) {
            let slice = fragments[start..<min(start + batch, fragments.count)]
            let delay = DispatchTimeInterval.microseconds(start / batch * 1_000)
            if start == 0 {
                slice.forEach { sendDatagram(.video, body: $0.encoded) }
            } else {
                queue.asyncAfter(deadline: .now() + delay) {
                    slice.forEach { self.sendDatagram(.video, body: $0.encoded) }
                }
            }
        }
    }

    private func remember(_ fragments: [RemoteDesktopVideoFragment], frameNumber: UInt32) {
        sentFrames[frameNumber] = fragments
        sentOrder.append(frameNumber)
        while sentOrder.count > Self.retainedFrameCount {
            sentFrames[sentOrder.removeFirst()] = nil
        }
    }

    private func sendDatagram(_ kind: RemoteDesktopDatagram.Kind, body: Data) {
        guard case let .udp(connection) = transport else { return }
        sendSequence += 1
        let datagram = RemoteDesktopDatagram(kind: kind, sessionTag: sessionTag, sequence: sendSequence, body: body)
        guard let bytes = try? cipher.seal(datagram, direction: .macToPhone) else { return }
        lastSentMicros = Self.nowMicros()
        connection.send(content: bytes, completion: .contentProcessed { _ in })
    }

    // MARK: Lifetime

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = Self.nowMicros()
        if now > lastHeardMicros + Self.silenceTimeoutMicros {
            end(reason: "timeout")
            return
        }
        if case .udp = transport, now > lastSentMicros + 1_000_000 {
            sendDatagram(.keepalive, body: Data())
        }
    }

    private func end(reason: String) {
        guard !isStopped else { return }
        tearDown(sendBye: true)
        onEnded?(reason)
    }

    private func tearDown(sendBye: Bool) {
        guard !isStopped else { return }
        if sendBye { sendDatagram(.bye, body: Data()) }
        isStopped = true
        timer?.cancel()
        timer = nil
        injector.releaseAll()
        capturer.stop()
        encoder = nil
        lastPicture = nil
        sentFrames = [:]
        sentOrder = []
        transport = .waiting
    }
}
