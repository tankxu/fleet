import Foundation

/// One H.264 access unit in the format both ends use: NAL units, each
/// preceded by its length as a 4-byte big-endian integer (AVCC). A keyframe
/// carries the sequence and picture parameter sets (NAL types 7 and 8) in
/// front, so the phone can build its decoder from any keyframe without a
/// separate message.
public struct RemoteDesktopAccessUnit: Sendable, Equatable {
    /// H.264 NAL unit types the phone looks at.
    public enum NALType: UInt8, Sendable {
        case idr = 5
        case sps = 7
        case pps = 8
    }

    /// The NAL units, without start codes or lengths.
    public var nalUnits: [Data]

    public init(nalUnits: [Data]) {
        self.nalUnits = nalUnits
    }

    /// Splits AVCC bytes into NAL units, or fails when a length overruns.
    public init?(avcc: Data) {
        var units: [Data] = []
        var offset = avcc.startIndex
        while offset < avcc.endIndex {
            guard avcc.endIndex - offset >= 4 else { return nil }
            var length = 0
            for index in offset..<(offset + 4) { length = length << 8 | Int(avcc[index]) }
            offset += 4
            guard length > 0, avcc.endIndex - offset >= length else { return nil }
            units.append(Data(avcc[offset..<(offset + length)]))
            offset += length
        }
        nalUnits = units
    }

    /// The AVCC bytes.
    public var avcc: Data {
        var data = Data()
        for unit in nalUnits {
            var length = UInt32(unit.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(unit)
        }
        return data
    }

    /// The sequence parameter set, when present.
    public var sps: Data? { nalUnits.first { Self.type(of: $0) == NALType.sps.rawValue } }
    /// The picture parameter set, when present.
    public var pps: Data? { nalUnits.first { Self.type(of: $0) == NALType.pps.rawValue } }
    /// Whether it holds an IDR picture (decodable on its own).
    public var isIDR: Bool { nalUnits.contains { Self.type(of: $0) == NALType.idr.rawValue } }

    /// The picture NAL units alone (parameter sets removed), as AVCC bytes for a decoder.
    public var pictureAVCC: Data {
        RemoteDesktopAccessUnit(nalUnits: nalUnits.filter {
            let type = Self.type(of: $0)
            return type != NALType.sps.rawValue && type != NALType.pps.rawValue
        }).avcc
    }

    private static func type(of nalUnit: Data) -> UInt8? {
        nalUnit.first.map { $0 & 0x1F }
    }
}
