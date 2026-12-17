import CmuxRemoteDesktopPrivate
import CoreGraphics
import Foundation

/// A display Fleet adds to the Mac while a phone views the virtual desktop.
///
/// It behaves like a plugged-in monitor: windows can be moved onto it and the
/// pointer can travel to it. It exists only as long as this object does, so
/// the Mac's display layout is back to normal as soon as the phone leaves.
final class RemoteDesktopVirtualDisplay {
    enum Error: Swift.Error {
        case unsupported
        case creationFailed
    }

    /// Whether this macOS can create virtual displays.
    static var isSupported: Bool { CmuxVirtualDisplayIsAvailable() }

    let displayID: CGDirectDisplayID
    let pointWidth: Int
    let pointHeight: Int
    /// The display's size in pixels (HiDPI: twice the points). Known up front:
    /// right after creation the system can still report no mode for it.
    var pixelSize: (width: Int, height: Int) { (pointWidth * 2, pointHeight * 2) }
    private let display: CGVirtualDisplay

    /// Creates a HiDPI display of `pointWidth` × `pointHeight` points (twice that in pixels).
    init(name: String, pointWidth: Int, pointHeight: Int) throws {
        guard Self.isSupported else { throw Error.unsupported }
        let width = max(640, min(pointWidth, 3000))
        let height = max(480, min(pointHeight, 3000))
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = DispatchQueue.main
        descriptor.name = name
        descriptor.maxPixelsWide = UInt32(width * 2)
        descriptor.maxPixelsHigh = UInt32(height * 2)
        // About 110 points per inch, so macOS picks sensible default text sizes.
        let millimetersPerPoint = 25.4 / 110
        descriptor.sizeInMillimeters = CGSize(width: Double(width) * millimetersPerPoint,
                                              height: Double(height) * millimetersPerPoint)
        descriptor.vendorID = 0xF1EE
        descriptor.productID = 0x0D01
        descriptor.serialNum = 0x0001
        guard let display = CGVirtualDisplay(descriptor: descriptor) else { throw Error.creationFailed }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: UInt32(width), height: UInt32(height), refreshRate: 60)]
        guard display.apply(settings) else { throw Error.creationFailed }
        self.display = display
        displayID = display.displayID
        self.pointWidth = width
        self.pointHeight = height
    }
}
