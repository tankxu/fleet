import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Captures one display with ScreenCaptureKit, already scaled to the size the
/// encoder wants and in the encoder's native pixel format, so no copy or
/// color conversion happens on the CPU.
final class RemoteDesktopCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    enum Error: Swift.Error {
        case displayNotFound
    }

    /// Called on `queue` for every new picture (unchanged screens deliver nothing).
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    /// Called on `queue` when the stream stops by itself (display removed, permission revoked).
    var onStop: ((Swift.Error?) -> Void)?

    private let queue: DispatchQueue
    private var stream: SCStream?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// The pixel size of a display.
    static func pixelSize(of displayID: CGDirectDisplayID) -> (width: Int, height: Int) {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else {
            return (Int(CGDisplayPixelsWide(displayID)), Int(CGDisplayPixelsHigh(displayID)))
        }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    /// Fits `width` × `height` inside the limits, keeping the aspect and even sizes (H.264 needs them).
    static func fitted(width: Int, height: Int, maxWidth: Int, maxHeight: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let scale = min(1, Double(max(maxWidth, 2)) / Double(width), Double(max(maxHeight, 2)) / Double(height))
        let fittedWidth = max(2, Int(Double(width) * scale) & ~1)
        let fittedHeight = max(2, Int(Double(height) * scale) & ~1)
        return (fittedWidth, fittedHeight)
    }

    /// Starts capturing. Retries briefly, since a display added a moment ago
    /// takes a little while to appear in ScreenCaptureKit's list.
    func start(displayID: CGDirectDisplayID, width: Int, height: Int, framesPerSecond: Int) async throws {
        var display: SCDisplay?
        for attempt in 0..<20 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            display = content.displays.first { $0.displayID == displayID }
            if display != nil { break }
            if attempt < 19 { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard let display else { throw Error.displayNotFound }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(framesPerSecond, 1)))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.queueDepth = 4
        configuration.showsCursor = true
        configuration.capturesAudio = false
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        stream.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Swift.Error) {
        queue.async { [weak self] in
            self?.stream = nil
            self?.onStop?(error)
        }
    }
}
