import CMUXMobileCore
import CoreGraphics
import Foundation

/// Turns the phone's input events into real mouse and keyboard events on one display.
///
/// Positions arrive as fractions of the display and are mapped to its bounds
/// in global coordinates, so the same events work for the main display and
/// for a virtual one placed anywhere in the arrangement.
final class RemoteDesktopInputInjector {
    private let displayID: CGDirectDisplayID
    private let source = CGEventSource(stateID: .hidSystemState)
    private var pressedButton: RemoteDesktopMouseButton?
    private var lastPoint: CGPoint?

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    func inject(_ event: RemoteDesktopInputEvent) {
        switch event {
        case let .pointerMove(x, y):
            let point = self.point(x: x, y: y)
            lastPoint = point
            let type: CGEventType
            switch pressedButton {
            case .left: type = .leftMouseDragged
            case .right: type = .rightMouseDragged
            case nil: type = .mouseMoved
            }
            post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                         mouseButton: pressedButton == .right ? .right : .left))

        case let .pointerButton(button, isDown, x, y, clickCount):
            let point = self.point(x: x, y: y)
            lastPoint = point
            let type: CGEventType = switch (button, isDown) {
            case (.left, true): .leftMouseDown
            case (.left, false): .leftMouseUp
            case (.right, true): .rightMouseDown
            case (.right, false): .rightMouseUp
            }
            pressedButton = isDown ? button : nil
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                mouseButton: button == .right ? .right : .left)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
            post(event)

        case let .scroll(dx, dy):
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            if let lastPoint { event?.location = lastPoint }
            post(event)

        case let .key(keyCode, isDown, modifiers):
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(clamping: keyCode), keyDown: isDown)
            event?.flags = Self.flags(modifiers)
            post(event)

        case let .text(text):
            typeText(text)
        }
    }

    /// Releases a held button (the phone went away mid-drag).
    func releaseAll() {
        guard let pressedButton, let lastPoint else { return }
        inject(.pointerButton(button: pressedButton, isDown: false,
                              x: fraction(lastPoint).x, y: fraction(lastPoint).y, clickCount: 1))
    }

    private func typeText(_ text: String) {
        // CGEvent carries at most 20 UTF-16 units per event.
        var units = Array(text.utf16)
        while !units.isEmpty {
            let chunk = Array(units.prefix(20))
            units.removeFirst(chunk.count)
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                chunk.withUnsafeBufferPointer { buffer in
                    event?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }
                post(event)
            }
        }
    }

    private func post(_ event: CGEvent?) {
        event?.post(tap: .cghidEventTap)
    }

    private func point(x: Double, y: Double) -> CGPoint {
        let bounds = CGDisplayBounds(displayID)
        let clampedX = min(max(x, 0), 1)
        let clampedY = min(max(y, 0), 1)
        return CGPoint(x: bounds.minX + clampedX * (bounds.width - 1), y: bounds.minY + clampedY * (bounds.height - 1))
    }

    private func fraction(_ point: CGPoint) -> (x: Double, y: Double) {
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 1, bounds.height > 1 else { return (0, 0) }
        return ((point.x - bounds.minX) / (bounds.width - 1), (point.y - bounds.minY) / (bounds.height - 1))
    }

    private static func flags(_ modifiers: RemoteDesktopModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }
}
