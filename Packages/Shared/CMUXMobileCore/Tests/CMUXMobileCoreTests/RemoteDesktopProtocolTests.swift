import Foundation
import Testing

@testable import CMUXMobileCore

@Suite("Remote desktop datagrams and wire values")
struct RemoteDesktopProtocolTests {
    private let key = RemoteDesktopDatagramCipher.makeKeyData()

    @Test("a sealed datagram opens with the same key and direction")
    func sealOpenRoundTrip() throws {
        let cipher = try #require(RemoteDesktopDatagramCipher(keyData: key))
        let datagram = RemoteDesktopDatagram(kind: .video, sessionTag: 0xA1B2_C3D4, sequence: 42, body: Data("frame".utf8))
        let bytes = try cipher.seal(datagram, direction: .macToPhone)
        #expect(bytes.count == RemoteDesktopDatagram.headerByteCount + 5 + RemoteDesktopDatagram.tagByteCount)
        #expect(try cipher.open(bytes, direction: .macToPhone) == datagram)
    }

    @Test("the body is not readable on the wire")
    func bodyIsEncrypted() throws {
        let cipher = try #require(RemoteDesktopDatagramCipher(keyData: key))
        let secret = Data("type your password".utf8)
        let bytes = try cipher.seal(RemoteDesktopDatagram(kind: .report, sessionTag: 1, sequence: 1, body: secret),
                                    direction: .phoneToMac)
        #expect(bytes.range(of: secret) == nil)
    }

    @Test("the wrong direction, key, or a flipped header bit fails to open")
    func tamperingFails() throws {
        let cipher = try #require(RemoteDesktopDatagramCipher(keyData: key))
        let other = try #require(RemoteDesktopDatagramCipher(keyData: RemoteDesktopDatagramCipher.makeKeyData()))
        let bytes = try cipher.seal(RemoteDesktopDatagram(kind: .hello, sessionTag: 7, sequence: 1, body: Data(count: 16)),
                                    direction: .phoneToMac)
        #expect(throws: RemoteDesktopDatagramCipher.Error.authenticationFailed) {
            try cipher.open(bytes, direction: .macToPhone)
        }
        #expect(throws: RemoteDesktopDatagramCipher.Error.authenticationFailed) {
            try other.open(bytes, direction: .phoneToMac)
        }
        var flipped = bytes
        flipped[3] ^= 0x01 // inside the session tag
        #expect(throws: RemoteDesktopDatagramCipher.Error.authenticationFailed) {
            try cipher.open(flipped, direction: .phoneToMac)
        }
    }

    @Test("an oversized body is refused before sealing")
    func oversizedBody() throws {
        let cipher = try #require(RemoteDesktopDatagramCipher(keyData: key))
        let body = Data(count: RemoteDesktopDatagram.maximumBodyByteCount + 1)
        #expect(throws: RemoteDesktopDatagramCipher.Error.bodyTooLarge) {
            try cipher.seal(RemoteDesktopDatagram(kind: .video, sessionTag: 1, sequence: 1, body: body), direction: .macToPhone)
        }
    }

    @Test("the replay window accepts each sequence once and drops very old ones")
    func replayWindow() {
        var window = RemoteDesktopReplayWindow()
        #expect(window.accept(1))
        #expect(window.accept(3))
        #expect(window.accept(2))
        #expect(!window.accept(2))
        #expect(window.accept(200))
        #expect(!window.accept(100))
        #expect(!window.accept(0))
    }

    @Test("fragments fit a datagram and join back into the access unit")
    func fragmentRoundTrip() throws {
        let unit = Data((0..<5000).map { UInt8($0 % 251) })
        let fragments = RemoteDesktopVideoFragment.fragments(of: unit, frameNumber: 9, isKeyframe: true, captureMicros: 77)
        #expect(fragments.count == 5)
        for fragment in fragments {
            #expect(fragment.encoded.count <= RemoteDesktopDatagram.maximumBodyByteCount)
            #expect(RemoteDesktopVideoFragment(decoding: fragment.encoded) == fragment)
        }
        #expect(fragments.reduce(Data()) { $0 + $1.data } == unit)
    }

    @Test("a receiver report round-trips with its NACKs")
    func reportRoundTrip() {
        let report = RemoteDesktopReceiverReport(
            receivedPackets: 100, lostPackets: 3, echoCaptureMicros: 123_456, holdMicros: 900,
            nacks: [RemoteDesktopNack(frameNumber: 4, fragmentIndex: 1),
                    RemoteDesktopNack(frameNumber: 5, fragmentIndex: RemoteDesktopNack.wholeFrame)]
        )
        #expect(report.encoded.count <= RemoteDesktopDatagram.maximumBodyByteCount)
        #expect(RemoteDesktopReceiverReport(decoding: report.encoded) == report)
    }

    @Test("a full report still fits one datagram")
    func fullReportFits() {
        let nacks = (0..<500).map { RemoteDesktopNack(frameNumber: UInt32($0), fragmentIndex: 0) }
        let report = RemoteDesktopReceiverReport(receivedPackets: 0, lostPackets: 0, echoCaptureMicros: 0,
                                                 holdMicros: 0, nacks: nacks)
        #expect(report.nacks.count == RemoteDesktopReceiverReport.maximumNackCount)
        #expect(report.encoded.count <= RemoteDesktopDatagram.maximumBodyByteCount)
    }

    @Test("input events round-trip through JSON")
    func inputEventsRoundTrip() throws {
        let request = RemoteDesktopInputRequest(sessionID: "s", events: [
            .pointerMove(x: 0.25, y: 0.5),
            .pointerButton(button: .right, isDown: true, x: 0.1, y: 0.9, clickCount: 2),
            .scroll(dx: 0, dy: -12.5),
            .key(keyCode: 36, isDown: true, modifiers: [.command, .shift]),
            .text("你好"),
        ])
        let wire = RemoteDesktopMobileWire()
        let object = try wire.jsonObject(request)
        #expect(try wire.decode(RemoteDesktopInputRequest.self, fromObject: object) == request)
    }

    @Test("the start reply uses snake_case keys")
    func startReplyKeys() throws {
        let reply = RemoteDesktopStartReply(sessionID: "a", desktopID: "main", pixelWidth: 1920, pixelHeight: 1080,
                                            udpPort: 50000, sessionTag: 5, tokenBase64: "dA==", keyBase64: "aw==")
        let object = try #require(try RemoteDesktopMobileWire().jsonObject(reply) as? [String: Any])
        #expect(object["udp_port"] as? Int == 50000)
        #expect(object["session_tag"] as? Int == 5)
        #expect(try RemoteDesktopMobileWire().decode(RemoteDesktopStartReply.self, fromObject: object) == reply)
    }

    @Test("access units split into NAL units and separate parameter sets")
    func accessUnitParts() throws {
        let sps = Data([0x67, 1, 2, 3])
        let pps = Data([0x68, 4])
        let idr = Data([0x65, 9, 9, 9])
        let bytes = RemoteDesktopAccessUnit(nalUnits: [sps, pps, idr]).avcc
        let unit = try #require(RemoteDesktopAccessUnit(avcc: bytes))
        #expect(unit.nalUnits == [sps, pps, idr])
        #expect(unit.sps == sps)
        #expect(unit.pps == pps)
        #expect(unit.isIDR)
        #expect(unit.pictureAVCC == RemoteDesktopAccessUnit(nalUnits: [idr]).avcc)
    }

    @Test("a truncated access unit does not split")
    func truncatedAccessUnit() {
        var bytes = RemoteDesktopAccessUnit(nalUnits: [Data([0x41, 1, 2, 3])]).avcc
        bytes.removeLast()
        #expect(RemoteDesktopAccessUnit(avcc: bytes) == nil)
    }
}

@Suite("Remote desktop frame assembly")
struct RemoteDesktopFrameAssemblerTests {
    private func fragments(_ frame: UInt32, key: Bool = false, size: Int = 3000) -> [RemoteDesktopVideoFragment] {
        RemoteDesktopVideoFragment.fragments(of: Data(repeating: UInt8(frame % 255), count: size),
                                             frameNumber: frame, isKeyframe: key, captureMicros: UInt64(frame) * 1000)
    }

    @Test("frames before the first keyframe are ignored")
    func waitsForKeyframe() {
        var assembler = RemoteDesktopFrameAssembler()
        for fragment in fragments(1) { #expect(assembler.ingest(fragment, nowMicros: 0).isEmpty) }
        var delivered: [UInt32] = []
        for fragment in fragments(2, key: true) { delivered += assembler.ingest(fragment, nowMicros: 0).map(\.frameNumber) }
        #expect(delivered == [2])
        #expect(!assembler.needsKeyframe)
    }

    @Test("out-of-order fragments still deliver frames in order")
    func reorders() {
        var fresh = RemoteDesktopFrameAssembler()
        var delivered: [UInt32] = []
        let key = fragments(1, key: true)
        for fragment in key { delivered += fresh.ingest(fragment, nowMicros: 0).map(\.frameNumber) }
        for fragment in (fragments(2) + fragments(3)).shuffled() {
            delivered += fresh.ingest(fragment, nowMicros: 0).map(\.frameNumber)
        }
        #expect(delivered == [1, 2, 3])
    }

    @Test("a missing fragment is NACKed after the grace period, then filled")
    func nacksMissingFragment() {
        var assembler = RemoteDesktopFrameAssembler()
        for fragment in fragments(1, key: true) { _ = assembler.ingest(fragment, nowMicros: 0) }
        let frame2 = fragments(2)
        _ = assembler.ingest(frame2[0], nowMicros: 1_000)
        _ = assembler.ingest(frame2[2], nowMicros: 1_000)
        #expect(assembler.takeNacks(nowMicros: 2_000).isEmpty) // still inside the reorder grace
        let nacks = assembler.takeNacks(nowMicros: 20_000)
        #expect(nacks == [RemoteDesktopNack(frameNumber: 2, fragmentIndex: 1)])
        #expect(assembler.takeNacks(nowMicros: 21_000).isEmpty) // not again so soon
        let delivered = assembler.ingest(frame2[1], nowMicros: 22_000)
        #expect(delivered.map(\.frameNumber) == [2])
        #expect(delivered.first?.data == Data(repeating: 2, count: 3000))
    }

    @Test("a frame that never arrives is NACKed whole")
    func nacksWholeFrame() {
        var assembler = RemoteDesktopFrameAssembler()
        for fragment in fragments(1, key: true) { _ = assembler.ingest(fragment, nowMicros: 0) }
        for fragment in fragments(3) { _ = assembler.ingest(fragment, nowMicros: 1_000) }
        #expect(assembler.takeNacks(nowMicros: 20_000) == [RemoteDesktopNack(frameNumber: 2, fragmentIndex: RemoteDesktopNack.wholeFrame)])
    }

    @Test("past the deadline a frame is skipped and only a keyframe resumes")
    func skipsAndWaitsForKeyframe() {
        var assembler = RemoteDesktopFrameAssembler()
        for fragment in fragments(1, key: true) { _ = assembler.ingest(fragment, nowMicros: 0) }
        for fragment in fragments(3) { _ = assembler.ingest(fragment, nowMicros: 1_000) }
        #expect(assembler.expire(nowMicros: 100_000).isEmpty)
        #expect(assembler.expire(nowMicros: 400_000).isEmpty) // 2 skipped, 3 dropped (no keyframe)
        #expect(assembler.needsKeyframe)
        var delivered: [UInt32] = []
        for fragment in fragments(4) { delivered += assembler.ingest(fragment, nowMicros: 410_000).map(\.frameNumber) }
        #expect(delivered.isEmpty)
        for fragment in fragments(5, key: true) { delivered += assembler.ingest(fragment, nowMicros: 420_000).map(\.frameNumber) }
        #expect(delivered == [5])
        #expect(!assembler.needsKeyframe)
    }

    @Test("sequence gaps count as loss until they are filled")
    func lossStatistics() {
        var assembler = RemoteDesktopFrameAssembler()
        for sequence: UInt64 in [1, 2, 5, 3] { assembler.noteSequence(sequence) }
        let report = assembler.takeReport(nowMicros: 0, nacks: [])
        #expect(report.receivedPackets == 4)
        #expect(report.lostPackets == 1)
        #expect(assembler.takeReport(nowMicros: 0, nacks: []).receivedPackets == 0)
    }

    @Test("frame numbers compare across wrap-around")
    func wrapAround() {
        #expect(RemoteDesktopFrameAssembler.isBefore(UInt32.max, 0))
        #expect(!RemoteDesktopFrameAssembler.isBefore(0, UInt32.max))
        #expect(!RemoteDesktopFrameAssembler.isBefore(5, 5))
    }
}

@Suite("Remote desktop bitrate control")
struct RemoteDesktopRateControllerTests {
    private func report(echo: UInt64, lost: UInt32 = 0) -> RemoteDesktopReceiverReport {
        RemoteDesktopReceiverReport(receivedPackets: 100, lostPackets: lost, echoCaptureMicros: echo, holdMicros: 0, nacks: [])
    }

    @Test("a clean path raises the bitrate up to the cap")
    func increases() {
        var controller = RemoteDesktopRateController()
        let start = controller.bitsPerSecond
        var now: UInt64 = 1_000_000
        for _ in 0..<200 {
            now += 300_000
            _ = controller.update(with: report(echo: now - 10_000), nowMicros: now)
        }
        #expect(controller.bitsPerSecond > start)
        #expect(controller.bitsPerSecond <= controller.policy.maximumBitsPerSecond)
    }

    @Test("rising delay or heavy loss lowers the bitrate")
    func decreases() {
        var controller = RemoteDesktopRateController()
        let start = controller.bitsPerSecond
        var now: UInt64 = 1_000_000
        _ = controller.update(with: report(echo: now - 10_000), nowMicros: now)
        now += 400_000
        #expect(controller.update(with: report(echo: now - 90_000), nowMicros: now) != nil)
        #expect(controller.bitsPerSecond < start)
        let afterDelay = controller.bitsPerSecond
        now += 400_000
        _ = controller.update(with: report(echo: now - 10_000, lost: 20), nowMicros: now)
        #expect(controller.bitsPerSecond < afterDelay)
    }

    @Test("the bitrate never falls under the floor")
    func floor() {
        var controller = RemoteDesktopRateController()
        var now: UInt64 = 1_000_000
        for _ in 0..<100 {
            now += 400_000
            _ = controller.update(with: report(echo: now - 10_000, lost: 100), nowMicros: now)
        }
        #expect(controller.bitsPerSecond == controller.policy.minimumBitsPerSecond)
    }
}
