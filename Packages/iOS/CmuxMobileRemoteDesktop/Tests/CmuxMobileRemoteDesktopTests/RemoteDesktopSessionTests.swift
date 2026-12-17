import CMUXMobileCore
@testable import CmuxMobileRemoteDesktop
import Foundation
import Testing

/// A controller that records calls and hands out scripted streams.
private actor FakeController: RemoteDesktopControlling {
    nonisolated let macHost: String? = nil
    private(set) var started: [RemoteDesktopStartRequest] = []
    private(set) var stopped: [String] = []
    private(set) var sentBatches: [[RemoteDesktopInputEvent]] = []
    private(set) var acked: [UInt32] = []
    private(set) var usedEvents = 0
    var startError: (any Error)?
    private var frameContinuation: AsyncStream<RemoteDesktopFrameEvent>.Continuation?
    private var stateContinuation: AsyncStream<RemoteDesktopStateEvent>.Continuation?

    func failStart(with error: any Error) { startError = error }

    func list() async throws -> RemoteDesktopMobileList {
        RemoteDesktopMobileList(desktops: [], canCaptureScreen: true, canControl: true, supportsVirtualDesktop: true)
    }

    func start(_ request: RemoteDesktopStartRequest) async throws -> RemoteDesktopStartReply {
        if let startError { throw startError }
        started.append(request)
        return RemoteDesktopStartReply(
            sessionID: "s1", desktopID: request.desktopID, pixelWidth: 2400, pixelHeight: 1100,
            udpPort: nil, sessionTag: 7, tokenBase64: Data(count: 16).base64EncodedString(),
            keyBase64: Data(count: 32).base64EncodedString()
        )
    }

    func stop(sessionID: String) async { stopped.append(sessionID) }

    func send(_ events: [RemoteDesktopInputEvent], sessionID: String) async throws {
        sentBatches.append(events)
        // Slow link: later input piles up while this batch is in flight.
        try? await Task.sleep(for: .milliseconds(20))
    }

    func requestKeyframe(sessionID: String) async {}
    func useEvents(sessionID: String) async throws { usedEvents += 1 }
    func ackFrame(_ frame: UInt32, sessionID: String) async { acked.append(frame) }

    func frameEvents() async -> AsyncStream<RemoteDesktopFrameEvent> {
        let (stream, continuation) = AsyncStream<RemoteDesktopFrameEvent>.makeStream()
        frameContinuation = continuation
        return stream
    }

    func stateEvents() async -> AsyncStream<RemoteDesktopStateEvent> {
        let (stream, continuation) = AsyncStream<RemoteDesktopStateEvent>.makeStream()
        stateContinuation = continuation
        return stream
    }

    func push(_ frame: RemoteDesktopFrameEvent) { frameContinuation?.yield(frame) }
    func push(_ state: RemoteDesktopStateEvent) { stateContinuation?.yield(state) }
}

@MainActor
@Suite struct RemoteDesktopSessionTests {
    private let virtualDesktop = RemoteDesktopMobileDesktop(
        id: "virtual", kind: .virtual, name: "Fleet", pixelWidth: 0, pixelHeight: 0, isStreaming: false
    )

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func withoutAnAddressVideoFallsBackToEventsAndFramesAreAcked() async {
        let controller = FakeController()
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())
        var received: [Data] = []
        session.onAccessUnit = { received.append($0) }

        await session.start(maxPixelWidth: 2556, maxPixelHeight: 1179, virtualPointWidth: 1300, virtualPointHeight: 600)

        #expect(session.phase == .streaming)
        #expect(session.transport == .relayed)
        #expect(session.pixelWidth == 2400)
        #expect(await controller.usedEvents == 1)
        let request = await controller.started.first
        #expect(request?.virtualPointWidth == 1300)
        #expect(request?.desktopID == "virtual")

        let payload = Data([0, 0, 0, 1, 0x65])
        await controller.push(RemoteDesktopFrameEvent(
            sessionID: "s1", frameNumber: 3, isKeyframe: true, captureMicros: 0, dataBase64: payload.base64EncodedString()
        ))
        await waitUntil { await controller.acked == [3] }
        #expect(received == [payload])
        #expect(await controller.acked == [3])
    }

    @Test func pointerMovesCoalesceWhileASendIsInFlight() async {
        let controller = FakeController()
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())
        await session.start(maxPixelWidth: 100, maxPixelHeight: 100, virtualPointWidth: nil, virtualPointHeight: nil)

        session.send([.pointerMove(x: 0.1, y: 0.1)])
        await waitUntil { await controller.sentBatches.count == 1 }
        // These arrive while the first batch is still sending.
        session.send([.pointerMove(x: 0.2, y: 0.2)])
        session.send([.pointerMove(x: 0.3, y: 0.3)])
        session.send([.pointerButton(button: .left, isDown: true, x: 0.3, y: 0.3, clickCount: 1)])
        session.send([.pointerMove(x: 0.4, y: 0.4)])
        session.send([.pointerMove(x: 0.5, y: 0.5)])

        await waitUntil { await controller.sentBatches.flatMap { $0 }.count >= 4 }
        let sent = await controller.sentBatches.flatMap { $0 }
        #expect(sent == [
            .pointerMove(x: 0.1, y: 0.1),
            .pointerMove(x: 0.3, y: 0.3),
            .pointerButton(button: .left, isDown: true, x: 0.3, y: 0.3, clickCount: 1),
            .pointerMove(x: 0.5, y: 0.5),
        ])
    }

    @Test func endedByTheMacShowsTheReasonAndStops() async {
        let controller = FakeController()
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())
        await session.start(maxPixelWidth: 100, maxPixelHeight: 100, virtualPointWidth: nil, virtualPointHeight: nil)

        await controller.push(RemoteDesktopStateEvent(sessionID: "s1", state: .ended, reason: "taken_over"))
        await waitUntil { await controller.stopped == ["s1"] }

        #expect(session.phase == .ended(RemoteDesktopSession.message(forReason: "taken_over")))
        #expect(await controller.stopped == ["s1"])
    }

    @Test func resizeUpdatesThePictureSize() async {
        let controller = FakeController()
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())
        await session.start(maxPixelWidth: 100, maxPixelHeight: 100, virtualPointWidth: nil, virtualPointHeight: nil)

        await controller.push(RemoteDesktopStateEvent(sessionID: "s1", state: .resized, pixelWidth: 1920, pixelHeight: 1080))
        await waitUntil { await MainActor.run { session.pixelWidth == 1920 } }

        #expect(session.pixelWidth == 1920)
        #expect(session.pixelHeight == 1080)
    }

    @Test func aRefusedStartFailsWithTheMappedMessage() async {
        let controller = FakeController()
        await controller.failStart(with: RemoteDesktopControlError(code: "unsupported", message: "x"))
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())

        await session.start(maxPixelWidth: 100, maxPixelHeight: 100, virtualPointWidth: 1300, virtualPointHeight: 600)

        #expect(session.phase == .failed(RemoteDesktopSession.message(
            for: RemoteDesktopControlError(code: "unsupported", message: "x")
        )))
        #expect(session.transport == .none)
    }

    @Test func stopTellsTheMacOnce() async {
        let controller = FakeController()
        let session = RemoteDesktopSession(desktop: virtualDesktop, controller: controller, network: RemoteDesktopNetwork())
        await session.start(maxPixelWidth: 100, maxPixelHeight: 100, virtualPointWidth: nil, virtualPointHeight: nil)

        await session.stop()
        await session.stop()

        #expect(await controller.stopped == ["s1"])
        #expect(session.phase == .ended(nil))
    }
}

#if os(iOS)
@Suite struct RemoteDesktopKeyCodeTests {
    @Test func lettersAndPunctuationMapToANSICodes() {
        #expect(RemoteDesktopKeyCode.code(for: "c") == 8)
        #expect(RemoteDesktopKeyCode.code(for: "C") == 8)
        #expect(RemoteDesktopKeyCode.code(for: "v") == 9)
        #expect(RemoteDesktopKeyCode.code(for: "1") == 18)
        #expect(RemoteDesktopKeyCode.code(for: " ") == RemoteDesktopKeyCode.space)
        #expect(RemoteDesktopKeyCode.code(for: "中") == nil)
    }
}
#endif
