import ApplicationServices
import CoreGraphics
import Foundation

/// The two macOS permissions remote desktop needs.
public struct RemoteDesktopPermissions {
    public init() {}

    /// Screen Recording: required to capture a display.
    public var canCaptureScreen: Bool { CGPreflightScreenCaptureAccess() }

    /// Accessibility: required to post mouse and keyboard events.
    public var canControl: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt for Screen Recording (once per app; later calls are no-ops).
    public func requestScreenCapture() {
        _ = CGRequestScreenCaptureAccess()
    }

    /// Shows the system prompt that opens Accessibility settings.
    public func requestControl() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}
