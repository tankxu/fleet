public import CryptoKit
public import Foundation

/// One encrypted UDP datagram of a remote desktop stream.
///
/// Wire layout (big-endian):
///
/// ```
/// 0   magic      UInt8   0xFD
/// 1   kind       UInt8   ``Kind``
/// 2   sessionTag UInt32  names the stream (``RemoteDesktopStartReply/sessionTag``)
/// 6   sequence   UInt64  per-direction packet counter, starting at 1
/// 14  sealed body + 16-byte Poly1305 tag
/// ```
///
/// The 14-byte header is authenticated as associated data. The nonce is a
/// 4-byte direction label followed by the sequence, so the two directions
/// never reuse a nonce under the shared key. Datagrams stay at or under
/// ``maximumDatagramByteCount`` so they fit Tailscale's 1280-byte MTU.
public struct RemoteDesktopDatagram: Sendable, Equatable {
    /// What a datagram carries.
    public enum Kind: UInt8, Sendable {
        /// Phone → Mac: opens the channel; body is the 16-byte token.
        case hello = 0x01
        /// Mac → phone: the hello was accepted.
        case helloAck = 0x02
        /// Mac → phone: one fragment of an access unit (``RemoteDesktopVideoFragment``).
        case video = 0x10
        /// Phone → Mac: receive statistics and NACKs (``RemoteDesktopReceiverReport``).
        case report = 0x20
        /// Phone → Mac: the decoder needs a keyframe.
        case keyframeRequest = 0x21
        /// Either way: keeps NAT and Tailscale paths warm.
        case keepalive = 0x30
        /// Either way: the sender is leaving.
        case bye = 0x3F
    }

    /// Which end sealed a datagram.
    public enum Direction: Sendable {
        case macToPhone
        case phoneToMac

        var nonceLabel: [UInt8] {
            switch self {
            case .macToPhone: [0x4D, 0x41, 0x43, 0x31] // "MAC1"
            case .phoneToMac: [0x50, 0x48, 0x4E, 0x31] // "PHN1"
            }
        }
    }

    public static let magic: UInt8 = 0xFD
    public static let headerByteCount = 14
    public static let tagByteCount = 16
    /// The largest datagram either side sends.
    public static let maximumDatagramByteCount = 1200
    /// The largest plaintext body that fits one datagram.
    public static let maximumBodyByteCount = maximumDatagramByteCount - headerByteCount - tagByteCount

    public var kind: Kind
    public var sessionTag: UInt32
    public var sequence: UInt64
    public var body: Data

    public init(kind: Kind, sessionTag: UInt32, sequence: UInt64, body: Data = Data()) {
        self.kind = kind
        self.sessionTag = sessionTag
        self.sequence = sequence
        self.body = body
    }

    /// Reads only the header, without opening the body: lets a receiver route
    /// a datagram to its session before decrypting.
    public static func peekHeader(_ bytes: Data) -> (kind: Kind, sessionTag: UInt32, sequence: UInt64)? {
        guard bytes.count >= headerByteCount + tagByteCount else { return nil }
        var reader = RemoteDesktopByteReader(bytes)
        guard reader.readUInt8() == magic,
              let rawKind = reader.readUInt8(), let kind = Kind(rawValue: rawKind),
              let tag = reader.readUInt32(), let sequence = reader.readUInt64() else { return nil }
        return (kind, tag, sequence)
    }

    fileprivate var header: Data {
        var writer = RemoteDesktopByteWriter()
        writer.write(Self.magic)
        writer.write(kind.rawValue)
        writer.write(sessionTag)
        writer.write(sequence)
        return writer.data
    }
}

/// Seals and opens ``RemoteDesktopDatagram`` values with the stream's key.
public struct RemoteDesktopDatagramCipher: Sendable {
    public enum Error: Swift.Error, Equatable {
        case malformed
        case bodyTooLarge
        case authenticationFailed
    }

    private let key: SymmetricKey

    /// - Parameter keyData: The 32-byte key from ``RemoteDesktopStartReply/keyBase64``.
    public init?(keyData: Data) {
        guard keyData.count == 32 else { return nil }
        key = SymmetricKey(data: keyData)
    }

    /// A fresh random key, for the Mac to hand out.
    public static func makeKeyData() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Seals a datagram into its wire bytes.
    public func seal(_ datagram: RemoteDesktopDatagram, direction: RemoteDesktopDatagram.Direction) throws -> Data {
        guard datagram.body.count <= RemoteDesktopDatagram.maximumBodyByteCount else { throw Error.bodyTooLarge }
        let header = datagram.header
        let box = try ChaChaPoly.seal(
            datagram.body,
            using: key,
            nonce: Self.nonce(direction: direction, sequence: datagram.sequence),
            authenticating: header
        )
        return header + box.ciphertext + box.tag
    }

    /// Opens wire bytes sealed by the other end.
    ///
    /// - Parameters:
    ///   - bytes: One received datagram.
    ///   - direction: The direction the datagram travelled (the sender's side).
    public func open(_ bytes: Data, direction: RemoteDesktopDatagram.Direction) throws -> RemoteDesktopDatagram {
        guard let (kind, tag, sequence) = RemoteDesktopDatagram.peekHeader(bytes) else { throw Error.malformed }
        let start = bytes.startIndex
        let header = bytes[start..<(start + RemoteDesktopDatagram.headerByteCount)]
        let sealed = bytes[(start + RemoteDesktopDatagram.headerByteCount)...]
        let ciphertext = sealed.dropLast(RemoteDesktopDatagram.tagByteCount)
        let tagBytes = sealed.suffix(RemoteDesktopDatagram.tagByteCount)
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: Self.nonce(direction: direction, sequence: sequence),
                ciphertext: ciphertext,
                tag: tagBytes
            )
            let body = try ChaChaPoly.open(box, using: key, authenticating: header)
            return RemoteDesktopDatagram(kind: kind, sessionTag: tag, sequence: sequence, body: body)
        } catch {
            throw Error.authenticationFailed
        }
    }

    private static func nonce(direction: RemoteDesktopDatagram.Direction, sequence: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = direction.nonceLabel
        withUnsafeBytes(of: sequence.bigEndian) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }
}

/// Rejects replayed or very old datagrams: a 64-wide sliding window over sequences.
public struct RemoteDesktopReplayWindow: Sendable {
    private var highest: UInt64 = 0
    private var mask: UInt64 = 0

    public init() {}

    /// Records `sequence` and says whether it is new. Call only after the datagram authenticated.
    public mutating func accept(_ sequence: UInt64) -> Bool {
        guard sequence > 0 else { return false }
        if sequence > highest {
            let shift = sequence - highest
            mask = shift >= 64 ? 0 : mask << shift
            mask |= 1
            highest = sequence
            return true
        }
        let offset = highest - sequence
        guard offset < 64 else { return false }
        let bit: UInt64 = 1 << offset
        guard mask & bit == 0 else { return false }
        mask |= bit
        return true
    }
}

/// One fragment of an access unit, the body of a ``RemoteDesktopDatagram/Kind/video`` datagram.
///
/// ```
/// 0   frameNumber    UInt32
/// 4   fragmentIndex  UInt16
/// 6   fragmentCount  UInt16
/// 8   flags          UInt8   bit 0: keyframe
/// 9   captureMicros  UInt64  the Mac's capture time, echoed back in reports
/// 17  data
/// ```
public struct RemoteDesktopVideoFragment: Sendable, Equatable {
    public static let headerByteCount = 17
    /// The most access-unit bytes one fragment carries.
    public static let maximumDataByteCount = RemoteDesktopDatagram.maximumBodyByteCount - headerByteCount

    public var frameNumber: UInt32
    public var fragmentIndex: UInt16
    public var fragmentCount: UInt16
    public var isKeyframe: Bool
    public var captureMicros: UInt64
    public var data: Data

    public init(frameNumber: UInt32, fragmentIndex: UInt16, fragmentCount: UInt16, isKeyframe: Bool,
                captureMicros: UInt64, data: Data) {
        self.frameNumber = frameNumber
        self.fragmentIndex = fragmentIndex
        self.fragmentCount = fragmentCount
        self.isKeyframe = isKeyframe
        self.captureMicros = captureMicros
        self.data = data
    }

    public var encoded: Data {
        var writer = RemoteDesktopByteWriter()
        writer.write(frameNumber)
        writer.write(fragmentIndex)
        writer.write(fragmentCount)
        writer.write(UInt8(isKeyframe ? 1 : 0))
        writer.write(captureMicros)
        writer.data.append(data)
        return writer.data
    }

    public init?(decoding body: Data) {
        var reader = RemoteDesktopByteReader(body)
        guard let frame = reader.readUInt32(), let index = reader.readUInt16(), let count = reader.readUInt16(),
              let flags = reader.readUInt8(), let capture = reader.readUInt64(),
              count > 0, index < count else { return nil }
        self.init(frameNumber: frame, fragmentIndex: index, fragmentCount: count, isKeyframe: flags & 1 == 1,
                  captureMicros: capture, data: reader.remaining)
    }

    /// Splits one access unit into fragments.
    public static func fragments(of accessUnit: Data, frameNumber: UInt32, isKeyframe: Bool,
                                 captureMicros: UInt64) -> [RemoteDesktopVideoFragment] {
        let size = maximumDataByteCount
        let count = max(1, (accessUnit.count + size - 1) / size)
        guard count <= Int(UInt16.max) else { return [] }
        return (0..<count).map { index in
            let lower = accessUnit.startIndex + index * size
            let upper = min(lower + size, accessUnit.endIndex)
            return RemoteDesktopVideoFragment(
                frameNumber: frameNumber,
                fragmentIndex: UInt16(index),
                fragmentCount: UInt16(count),
                isKeyframe: isKeyframe,
                captureMicros: captureMicros,
                data: Data(accessUnit[lower..<upper])
            )
        }
    }
}

/// A missing fragment the phone asks the Mac to send again.
public struct RemoteDesktopNack: Sendable, Equatable, Hashable {
    /// Every fragment of the frame (its fragment count is not known yet).
    public static let wholeFrame: UInt16 = .max

    public var frameNumber: UInt32
    public var fragmentIndex: UInt16

    public init(frameNumber: UInt32, fragmentIndex: UInt16) {
        self.frameNumber = frameNumber
        self.fragmentIndex = fragmentIndex
    }
}

/// The body of a ``RemoteDesktopDatagram/Kind/report`` datagram.
///
/// ```
/// 0   receivedPackets  UInt32  since the previous report
/// 4   lostPackets      UInt32  sequence gaps since the previous report
/// 8   echoCaptureMicros UInt64 captureMicros of the newest frame completed
/// 16  holdMicros       UInt32  how long the phone held that echo before sending
/// 20  nackCount        UInt16
/// 22  nacks            nackCount × (frameNumber UInt32, fragmentIndex UInt16)
/// ```
public struct RemoteDesktopReceiverReport: Sendable, Equatable {
    /// Keeps a report inside one datagram.
    public static let maximumNackCount = 128

    public var receivedPackets: UInt32
    public var lostPackets: UInt32
    public var echoCaptureMicros: UInt64
    public var holdMicros: UInt32
    public var nacks: [RemoteDesktopNack]

    public init(receivedPackets: UInt32, lostPackets: UInt32, echoCaptureMicros: UInt64, holdMicros: UInt32,
                nacks: [RemoteDesktopNack]) {
        self.receivedPackets = receivedPackets
        self.lostPackets = lostPackets
        self.echoCaptureMicros = echoCaptureMicros
        self.holdMicros = holdMicros
        self.nacks = Array(nacks.prefix(Self.maximumNackCount))
    }

    public var encoded: Data {
        var writer = RemoteDesktopByteWriter()
        writer.write(receivedPackets)
        writer.write(lostPackets)
        writer.write(echoCaptureMicros)
        writer.write(holdMicros)
        writer.write(UInt16(nacks.count))
        for nack in nacks {
            writer.write(nack.frameNumber)
            writer.write(nack.fragmentIndex)
        }
        return writer.data
    }

    public init?(decoding body: Data) {
        var reader = RemoteDesktopByteReader(body)
        guard let received = reader.readUInt32(), let lost = reader.readUInt32(),
              let echo = reader.readUInt64(), let hold = reader.readUInt32(),
              let count = reader.readUInt16(), Int(count) <= Self.maximumNackCount else { return nil }
        var nacks: [RemoteDesktopNack] = []
        for _ in 0..<count {
            guard let frame = reader.readUInt32(), let index = reader.readUInt16() else { return nil }
            nacks.append(RemoteDesktopNack(frameNumber: frame, fragmentIndex: index))
        }
        self.init(receivedPackets: received, lostPackets: lost, echoCaptureMicros: echo, holdMicros: hold, nacks: nacks)
    }
}

struct RemoteDesktopByteWriter {
    var data = Data()

    mutating func write(_ value: UInt8) { data.append(value) }
    mutating func write(_ value: UInt16) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func write(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func write(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
}

struct RemoteDesktopByteReader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var remaining: Data { Data(data[offset...]) }

    mutating func readUInt8() -> UInt8? {
        guard offset < data.endIndex else { return nil }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func readUInt16() -> UInt16? { read(2).map { UInt16($0) } }
    mutating func readUInt32() -> UInt32? { read(4).map { UInt32($0) } }
    mutating func readUInt64() -> UInt64? { read(8) }

    private mutating func read(_ count: Int) -> UInt64? {
        guard data.endIndex - offset >= count else { return nil }
        var value: UInt64 = 0
        for index in offset..<(offset + count) {
            value = value << 8 | UInt64(data[index])
        }
        offset += count
        return value
    }
}
