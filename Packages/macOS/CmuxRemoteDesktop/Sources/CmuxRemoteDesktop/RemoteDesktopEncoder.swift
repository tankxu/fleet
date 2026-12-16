import CMUXMobileCore
import CoreMedia
import Foundation
import VideoToolbox

/// One encoded picture, ready to send.
struct RemoteDesktopEncodedFrame {
    /// AVCC bytes (``RemoteDesktopAccessUnit``); keyframes start with SPS and PPS.
    var accessUnit: Data
    var isKeyframe: Bool
    var captureMicros: UInt64
}

/// Hardware H.264 encoder tuned for interactive use: no B-frames, low-latency
/// rate control, keyframes only when asked for.
final class RemoteDesktopEncoder {
    enum Error: Swift.Error {
        case sessionCreationFailed(OSStatus)
    }

    let width: Int
    let height: Int
    private let session: VTCompressionSession
    private let output: (RemoteDesktopEncodedFrame) -> Void

    /// - Parameter output: Called on VideoToolbox's thread for every encoded frame.
    init(width: Int, height: Int, framesPerSecond: Int, bitsPerSecond: Int,
         output: @escaping (RemoteDesktopEncodedFrame) -> Void) throws {
        self.width = width
        self.height = height
        self.output = output
        let specification = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
        ] as CFDictionary
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw Error.sessionCreationFailed(status) }
        session = created
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, framesPerSecond as CFNumber)
        // Keyframes come on request (a new viewer or a loss the phone could not
        // repair); this only bounds how long a stream can go without one.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, (framesPerSecond * 30) as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 30 as CFNumber)
        setBitrate(bitsPerSecond)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
    }

    /// Changes the target bitrate; takes effect within a frame or two.
    func setBitrate(_ bitsPerSecond: Int) {
        set(kVTCompressionPropertyKey_AverageBitRate, bitsPerSecond as CFNumber)
        // Cap any one second at 1.5× the average so a burst cannot flood the path.
        let bytesPerSecond = Double(bitsPerSecond) * 1.5 / 8
        set(kVTCompressionPropertyKey_DataRateLimits, [bytesPerSecond, 1.0] as CFArray)
    }

    /// Encodes one captured picture.
    func encode(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime, captureMicros: UInt64, forceKeyframe: Bool) {
        let properties: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: .invalid,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { [output] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer,
                  let frame = Self.encodedFrame(sampleBuffer, captureMicros: captureMicros) else { return }
            output(frame)
        }
    }

    private func set(_ key: CFString, _ value: CFTypeRef?) {
        VTSessionSetProperty(session, key: key, value: value)
    }

    private static func encodedFrame(_ sampleBuffer: CMSampleBuffer, captureMicros: UInt64) -> RemoteDesktopEncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var picture = Data(count: length)
        let copied = picture.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copied == noErr else { return nil }
        let isKeyframe = !Self.isNotSync(sampleBuffer)
        var accessUnit = Data()
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            accessUnit = RemoteDesktopAccessUnit(nalUnits: Self.parameterSets(format)).avcc
        }
        // VideoToolbox already writes 4-byte big-endian NAL lengths (AVCC).
        accessUnit.append(picture)
        return RemoteDesktopEncodedFrame(accessUnit: accessUnit, isKeyframe: isKeyframe, captureMicros: captureMicros)
    }

    private static func isNotSync(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[CFString: Any]],
              let first = attachments.first else { return false }
        return first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
    }

    private static func parameterSets(_ format: CMFormatDescription) -> [Data] {
        var count = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        )
        return (0..<count).compactMap { index in
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let pointer else { return nil }
            return Data(bytes: pointer, count: size)
        }
    }
}
