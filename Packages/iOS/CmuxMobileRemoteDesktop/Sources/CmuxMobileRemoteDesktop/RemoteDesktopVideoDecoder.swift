#if os(iOS)
import AVFoundation
import CMUXMobileCore
import CoreMedia
import UIKit

/// Shows decoded video: a view whose layer is an `AVSampleBufferDisplayLayer`,
/// so the system's hardware decoder does the work and frames go straight to
/// the screen.
final class RemoteDesktopVideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        // The layer class above guarantees the type.
        layer as! AVSampleBufferDisplayLayer // swiftlint:disable:this force_cast
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resizeAspect
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Turns AVCC access units into sample buffers for the display layer.
@MainActor
final class RemoteDesktopVideoDecoder {
    /// Called when the picture cannot continue without a keyframe.
    var onNeedsKeyframe: (() -> Void)?
    /// Called with the picture's pixel size whenever it changes.
    var onSize: ((CGSize) -> Void)?

    private let renderer: AVSampleBufferVideoRenderer
    private var format: CMVideoFormatDescription?
    private var parameterSets: (sps: Data, pps: Data)?
    private var waitingForKeyframe = true

    init(view: RemoteDesktopVideoView) {
        renderer = view.displayLayer.sampleBufferRenderer
    }

    func enqueue(accessUnit bytes: Data) {
        guard let unit = RemoteDesktopAccessUnit(avcc: bytes) else { return }
        if let sps = unit.sps, let pps = unit.pps, parameterSets?.sps != sps || parameterSets?.pps != pps {
            makeFormat(sps: sps, pps: pps)
        }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            resync()
        }
        if waitingForKeyframe {
            guard unit.isIDR else { return }
            waitingForKeyframe = false
        }
        guard let format, let sample = Self.sampleBuffer(unit.pictureAVCC, format: format) else {
            resync()
            return
        }
        renderer.enqueue(sample)
    }

    /// Drops what is queued and waits for the next keyframe.
    func resync() {
        waitingForKeyframe = true
        onNeedsKeyframe?()
    }

    private func makeFormat(sps: Data, pps: Data) {
        var created: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes -> OSStatus in
                guard let spsBase = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsBytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                let pointers = [spsBase, ppsBase]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &created
                )
            }
        }
        guard status == noErr, let created else { return }
        format = created
        parameterSets = (sps, pps)
        let dimensions = CMVideoFormatDescriptionGetDimensions(created)
        onSize?(CGSize(width: Int(dimensions.width), height: Int(dimensions.height)))
    }

    private static func sampleBuffer(_ picture: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard !picture.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: picture.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: picture.count, flags: 0, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = picture.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0,
                                                 dataLength: picture.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        var size = picture.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
#endif
