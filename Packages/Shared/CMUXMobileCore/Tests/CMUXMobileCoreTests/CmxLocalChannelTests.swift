import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

/// The encrypted local-network channel: a client and a Mac end over an
/// in-memory pipe, checking what an eavesdropper sees and what an impostor
/// can do.
@Suite struct CmxLocalChannelTests {
    /// One end of an in-memory byte pipe. Everything it sends is also kept in
    /// `sent`, so a test can inspect the wire bytes.
    private actor PipeEnd: CmxByteTransport {
        /// Holds the iterator outside actor storage; only one reader at a time.
        private final class Reader: @unchecked Sendable {
            var iterator: AsyncStream<Data>.Iterator
            init(_ stream: AsyncStream<Data>) { iterator = stream.makeAsyncIterator() }
        }

        private let reader: Reader
        private let outgoing: AsyncStream<Data>.Continuation
        private(set) var sent = Data()

        init(incoming: AsyncStream<Data>, outgoing: AsyncStream<Data>.Continuation) {
            reader = Reader(incoming)
            self.outgoing = outgoing
        }

        func connect() async throws {}
        func receive() async throws -> Data? {
            var iterator = reader.iterator
            let next = await iterator.next()
            reader.iterator = iterator
            return next
        }
        func send(_ data: Data) async throws {
            sent.append(data)
            outgoing.yield(data)
        }
        func close() async { outgoing.finish() }
    }

    private func pipe() -> (PipeEnd, PipeEnd) {
        let (aToB, aToBContinuation) = AsyncStream<Data>.makeStream()
        let (bToA, bToAContinuation) = AsyncStream<Data>.makeStream()
        return (
            PipeEnd(incoming: bToA, outgoing: aToBContinuation),
            PipeEnd(incoming: aToB, outgoing: bToAContinuation)
        )
    }

    private let secret = SymmetricKey(size: .bits256)

    /// Dials a client and accepts it on the Mac end, as the host does.
    private func establish(
        clientKey: SymmetricKey,
        macKey: SymmetricKey?,
        source: CmxLocalChannelKeySource = .pairing(pairingID: "p1")
    ) async throws -> (client: CmxLocalChannelTransport, mac: CmxLocalChannelTransport, wire: PipeEnd) {
        let (phoneEnd, macEnd) = pipe()
        let client = CmxLocalChannelTransport.client(inner: phoneEnd) { (source, clientKey) }
        async let connected: Void = client.connect()
        guard case let .sealed(remainder)? = try await CmxLocalChannelSniffer.classify(macEnd) else {
            throw CmxLocalChannelError.malformedHandshake
        }
        let mac = CmxLocalChannelTransport.mac(inner: macEnd, bufferedBytes: remainder)
        let macError: (any Error)?
        do {
            try await mac.accept { _ in macKey }
            macError = nil
        } catch {
            macError = error
        }
        try await connected
        if let macError { throw macError }
        return (client, mac, phoneEnd)
    }

    @Test func pairedDeviceExchangesSealedBytesBothWays() async throws {
        let key = CmxLocalChannel.channelKey(pairingSecret: secret)
        let (client, mac, wire) = try await establish(clientKey: key, macKey: key)
        let request = Data("{\"method\":\"workspace.list\",\"secret\":\"hunter2\"}".utf8)
        try await client.send(request)
        #expect(try await mac.receive() == request)
        let reply = Data("terminal output".utf8)
        try await mac.send(reply)
        #expect(try await client.receive() == reply)
        // An eavesdropper on the wire sees neither payload.
        let onWire = await wire.sent
        #expect(onWire.range(of: Data("hunter2".utf8)) == nil)
        #expect(onWire.range(of: Data("workspace.list".utf8)) == nil)
    }

    @Test func largeWritesAreSplitIntoRecordsAndReassembled() async throws {
        let key = CmxLocalChannel.channelKey(pairingSecret: secret)
        let (client, mac, _) = try await establish(clientKey: key, macKey: key)
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        try await client.send(payload)
        var received = Data()
        while received.count < payload.count {
            received.append(try #require(try await mac.receive()))
        }
        #expect(received == payload)
    }

    @Test func macWithoutTheKeyIsRejectedByTheClient() async throws {
        let impostorKey = SymmetricKey(size: .bits256)
        await #expect(throws: CmxLocalChannelError.macProofMismatch) {
            _ = try await establish(
                clientKey: CmxLocalChannel.channelKey(pairingSecret: secret),
                macKey: impostorKey
            )
        }
    }

    @Test func revokedPairingIsReportedAsUnknownKey() async throws {
        await #expect(throws: CmxLocalChannelError.unknownKey) {
            _ = try await establish(
                clientKey: CmxLocalChannel.channelKey(pairingSecret: secret),
                macKey: nil
            )
        }
    }

    @Test func offerKeyedChannelEstablishes() async throws {
        let offer = try CmxPairingEnrollmentOffer(codeID: "code", key: CmxDevicePairingCrypto().randomBytes(count: 32))
        let key = CmxLocalChannel.channelKey(offer: offer)
        let (client, mac, _) = try await establish(clientKey: key, macKey: key, source: .offer(codeID: "code"))
        try await client.send(Data("enroll".utf8))
        #expect(try await mac.receive() == Data("enroll".utf8))
    }

    @Test func tamperedOrReplayedRecordFailsAuthentication() async throws {
        let key = SymmetricKey(size: .bits256)
        let handshake = CmxLocalChannel.ClientHandshake(source: .pairing(pairingID: "p1"), key: key)
        let hello = try CmxLocalChannel.ClientHello(body: handshake.helloBody)
        let (reply, macCiphers) = try hello.accept(key: key)
        var clientCiphers = try handshake.finish(replyBody: reply)
        var macReceive = macCiphers.receive

        let first = try clientCiphers.send.seal(Data("one".utf8))
        var tampered = first
        tampered[tampered.startIndex] ^= 0x01
        var probe = macReceive
        #expect(throws: CmxLocalChannelError.recordAuthenticationFailed) { try probe.open(tampered) }

        #expect(try macReceive.open(first) == Data("one".utf8))
        // Replaying the first record against the advanced counter fails.
        #expect(throws: CmxLocalChannelError.recordAuthenticationFailed) { try macReceive.open(first) }
    }

    @Test func plaintextConnectionIsReplayedUnchanged() async throws {
        let (phoneEnd, macEnd) = pipe()
        let frame = try MobileSyncFrameCodec.encodeFrame(Data("{}".utf8))
        try await phoneEnd.send(frame)
        guard case let .plain(prefix)? = try await CmxLocalChannelSniffer.classify(macEnd) else {
            Issue.record("a length-prefixed frame must sniff as plaintext")
            return
        }
        let replaying = CmxReplayingByteTransport(inner: macEnd, prefix: prefix)
        #expect(try await replaying.receive() == frame)
    }
}
