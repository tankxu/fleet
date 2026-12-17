import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// The two macOS permissions remote desktop needs.
public struct RemoteDesktopPermissions {
    public init() {}

    /// Screen Recording: required to capture a display.
    public var canCaptureScreen: Bool { CGPreflightScreenCaptureAccess() }

    /// Control of the whole Mac: required to post mouse and keyboard events.
    ///
    /// Up to macOS 26 this is the Accessibility grant, on macOS 27.0–27.2 Device
    /// Control and Data Access (both answered by `AXIsProcessTrusted()`). From macOS 27.3 it is
    /// System & App Protection Override, which can be limited to chosen apps;
    /// `AXIsProcessTrusted()` is then true for any partial grant, while the
    /// HID-level events remote desktop posts are dropped unless the grant
    /// covers all apps. So where the system knows the all-apps target, ask
    /// for that one.
    public var canControl: Bool {
        guard let option = Self.axConstant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let allApps = Self.axConstant("kAXTrustedCheckTargetAllApplications") else {
            return AXIsProcessTrusted()
        }
        return AXIsProcessTrustedWithOptions([option: allApps] as CFDictionary)
    }

    /// A CFString constant that only newer macOS versions export (read at run
    /// time so the app still links and runs on older systems).
    private static func axConstant(_ name: String) -> CFString? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil } // RTLD_DEFAULT
        return symbol.assumingMemoryBound(to: CFString?.self).pointee
    }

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
