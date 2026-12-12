public import CryptoKit
public import Foundation

/// One end of an encrypted local-network channel (see ``CmxLocalChannel``),
/// wrapping a plain TCP transport.
///
/// The client end (``client(inner:handshakeTimeoutNanoseconds:resolveKey:)``)
/// dials and runs the handshake in ``connect()``; the key is resolved at
/// connect time, so a device that enrolled moments ago reconnects with its new
/// pairing secret. The Mac end (``mac(inner:bufferedBytes:)``) wraps a
/// connection the host already accepted and sniffed (see
/// ``CmxLocalChannelSniffer``); ``accept(lookup:timeoutNanoseconds:)`` runs
/// its half of the handshake and ``connect()`` is a no-op. Once established,
/// every byte sent or received is sealed.
public actor CmxLocalChannelTransport: CmxByteTransport {
    /// Resolves which key the client uses, and the key itself.
    public typealias KeyResolver = @Sendable () async throws -> (source: CmxLocalChannelKeySource, key: SymmetricKey)
    /// The channel key for a requested source, or `nil` when the Mac has none.
    public typealias KeyLookup = @Sendable (CmxLocalChannelKeySource) async -> SymmetricKey?

    /// How long the peer has to send its handshake message.
    public static let defaultHandshakeTimeoutNanoseconds: UInt64 = 10_000_000_000

    private enum Role {
        case client(KeyResolver, timeoutNanoseconds: UInt64)
        case mac
    }

    private static let maximumSealedRecordByteCount =
        CmxLocalChannel.maximumPlaintextRecordByteCount + CmxLocalChannel.tagByteCount

    private let inner: any CmxByteTransport
    private let role: Role
    private var buffer: Data
    private var ciphers: CmxLocalChannel.Ciphers?

    private init(inner: any CmxByteTransport, role: Role, bufferedBytes: Data) {
        self.inner = inner
        self.role = role
        buffer = bufferedBytes
    }

    /// The client end over an unconnected `inner` transport.
    public static func client(
        inner: any CmxByteTransport,
        handshakeTimeoutNanoseconds: UInt64 = defaultHandshakeTimeoutNanoseconds,
        resolveKey: @escaping KeyResolver
    ) -> CmxLocalChannelTransport {
        CmxLocalChannelTransport(
            inner: inner,
            role: .client(resolveKey, timeoutNanoseconds: handshakeTimeoutNanoseconds),
            bufferedBytes: Data()
        )
    }

    /// The Mac end over a connected `inner` transport.
    /// - Parameter bufferedBytes: Bytes the sniffer already read after the magic.
    public static func mac(inner: any CmxByteTransport, bufferedBytes: Data) -> CmxLocalChannelTransport {
        CmxLocalChannelTransport(inner: inner, role: .mac, bufferedBytes: bufferedBytes)
    }

    // MARK: - Handshake

    public func connect() async throws {
        guard case let .client(resolveKey, timeout) = role else { return }
        let (source, key) = try await resolveKey()
        try await inner.connect()
        let handshake = CmxLocalChannel.ClientHandshake(source: source, key: key)
        try await inner.send(CmxLocalChannel.magic + CmxLocalChannel.Record.encode(handshake.helloBody))
        do {
            guard let reply = try await handshakeRecord(timeoutNanoseconds: timeout) else {
                throw CmxLocalChannelError.handshakeFailed
            }
            ciphers = try handshake.finish(replyBody: reply)
        } catch {
            await inner.close()
            throw error
        }
    }

    /// Runs the Mac side of the handshake.
    /// - Returns: The key source the client authenticated with.
    /// - Throws: ``CmxLocalChannelError``; the transport is closed on failure.
    @discardableResult
    public func accept(
        lookup: KeyLookup,
        timeoutNanoseconds: UInt64 = defaultHandshakeTimeoutNanoseconds
    ) async throws -> CmxLocalChannelKeySource {
        do {
            guard let body = try await handshakeRecord(timeoutNanoseconds: timeoutNanoseconds) else {
                throw CmxLocalChannelError.handshakeFailed
            }
            let hello = try CmxLocalChannel.ClientHello(body: body)
            guard let key = await lookup(hello.source) else {
                try? await inner.send(CmxLocalChannel.Record.encode(CmxLocalChannel.ClientHello.rejectionBody))
                throw CmxLocalChannelError.unknownKey
            }
            let (reply, established) = try hello.accept(key: key)
            try await inner.send(CmxLocalChannel.Record.encode(reply))
            ciphers = established
            return hello.source
        } catch {
            await inner.close()
            throw error
        }
    }

    /// The peer's handshake record. A peer that stalls past the deadline has
    /// its connection closed, so it cannot hold the socket open.
    private func handshakeRecord(timeoutNanoseconds: UInt64) async throws -> Data? {
        let inner = inner
        let watchdog = Task {
            try await Task.sleep(nanoseconds: timeoutNanoseconds)
            await inner.close()
        }
        defer { watchdog.cancel() }
        do {
            return try await nextRecord(maximumByteCount: CmxLocalChannel.maximumHandshakeRecordByteCount)
        } catch let error as CmxLocalChannelError {
            throw error
        } catch {
            throw CmxLocalChannelError.handshakeFailed
        }
    }

    // MARK: - Byte transport

    public func receive() async throws -> Data? {
        guard ciphers != nil else { throw CmxLocalChannelError.notEstablished }
        guard let body = try await nextRecord(maximumByteCount: Self.maximumSealedRecordByteCount) else {
            return nil
        }
        guard var cipher = ciphers?.receive else { throw CmxLocalChannelError.notEstablished }
        let plaintext = try cipher.open(body)
        ciphers?.receive = cipher
        return plaintext
    }

    public func send(_ data: Data) async throws {
        guard var cipher = ciphers?.send else { throw CmxLocalChannelError.notEstablished }
        var records = Data()
        var offset = data.startIndex
        repeat {
            let end = data.index(
                offset,
                offsetBy: CmxLocalChannel.maximumPlaintextRecordByteCount,
                limitedBy: data.endIndex
            ) ?? data.endIndex
            records.append(CmxLocalChannel.Record.encode(try cipher.seal(Data(data[offset..<end]))))
            offset = end
        } while offset < data.endIndex
        // Store the advanced counter before suspending, so a concurrent send
        // seals with the next nonce.
        ciphers?.send = cipher
        try await inner.send(records)
    }

    public func close() async {
        await inner.close()
    }

    /// The next record body, or `nil` when the peer closed cleanly between
    /// records.
    private func nextRecord(maximumByteCount: Int) async throws -> Data? {
        while true {
            if let body = try CmxLocalChannel.Record.next(from: &buffer, maximumByteCount: maximumByteCount) {
                return body
            }
            guard let chunk = try await inner.receive() else {
                guard buffer.isEmpty else { throw CmxLocalChannelError.recordAuthenticationFailed }
                return nil
            }
            buffer.append(chunk)
        }
    }
}

/// Tells a sealed local-channel connection from a plaintext one by its first
/// four bytes (see ``CmxLocalChannel/magic``).
public enum CmxLocalChannelSniffer {
    /// What the first bytes of a connection were.
    public enum Kind: Sendable {
        /// A sealed channel; `remainder` follows the magic.
        case sealed(remainder: Data)
        /// A plaintext connection; `prefix` must be replayed to the reader.
        case plain(prefix: Data)
    }

    /// Reads from a connected transport until the protocol is known.
    /// - Returns: `nil` when the peer closed before sending four bytes.
    public static func classify(_ transport: any CmxByteTransport) async throws -> Kind? {
        var buffer = Data()
        while buffer.count < CmxLocalChannel.magic.count {
            guard let chunk = try await transport.receive() else { return nil }
            buffer.append(chunk)
        }
        if buffer.prefix(CmxLocalChannel.magic.count) == CmxLocalChannel.magic {
            return .sealed(remainder: Data(buffer.dropFirst(CmxLocalChannel.magic.count)))
        }
        return .plain(prefix: buffer)
    }
}

/// A connected transport whose first read replays bytes a sniffer consumed.
/// ``connect()`` is a no-op because the inner transport is already connected.
public actor CmxReplayingByteTransport: CmxByteTransport {
    private let inner: any CmxByteTransport
    private var prefix: Data?

    public init(inner: any CmxByteTransport, prefix: Data) {
        self.inner = inner
        self.prefix = prefix.isEmpty ? nil : prefix
    }

    public func connect() async throws {}

    public func receive() async throws -> Data? {
        if let prefix {
            self.prefix = nil
            return prefix
        }
        return try await inner.receive()
    }

    public func send(_ data: Data) async throws {
        try await inner.send(data)
    }

    public func close() async {
        await inner.close()
    }
}
