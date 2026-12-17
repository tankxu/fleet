import Foundation

/// Which kind of desktop a ``RemoteDesktopMobileDesktop`` is.
public enum RemoteDesktopKind: String, Codable, Sendable, Equatable {
    /// The Mac's main display: what is on its screen right now.
    case main
    /// A display Fleet adds on demand, sized for the phone. It exists only
    /// while a phone is viewing it, so it never changes the Mac's normal
    /// display layout otherwise.
    case virtual
}

/// One desktop a phone can view and control.
public struct RemoteDesktopMobileDesktop: Codable, Sendable, Equatable, Identifiable {
    /// `main` or `virtual`.
    public var id: String
    public var kind: RemoteDesktopKind
    /// The display's name on the Mac.
    public var name: String
    /// The display's size in pixels; `0` for a virtual display that does not exist yet.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Whether some phone is streaming it now.
    public var isStreaming: Bool
    /// The last picture a phone saw of it, a small JPEG (base64), for the card.
    public var thumbnailBase64: String?

    public init(id: String, kind: RemoteDesktopKind, name: String, pixelWidth: Int, pixelHeight: Int, isStreaming: Bool,
                thumbnailBase64: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isStreaming = isStreaming
        self.thumbnailBase64 = thumbnailBase64
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case name
        case pixelWidth = "pixel_width"
        case pixelHeight = "pixel_height"
        case isStreaming = "is_streaming"
        case thumbnailBase64 = "thumbnail_b64"
    }
}

/// The reply to `mobile.remote_desktop.list`.
public struct RemoteDesktopMobileList: Codable, Sendable, Equatable {
    public var desktops: [RemoteDesktopMobileDesktop]
    /// Whether Fleet may record the Mac's screen (System Settings → Privacy → Screen Recording).
    public var canCaptureScreen: Bool
    /// Whether Fleet may control the Mac (System Settings → Privacy → Accessibility).
    public var canControl: Bool
    /// Whether this Mac can add a virtual display.
    public var supportsVirtualDesktop: Bool

    public init(desktops: [RemoteDesktopMobileDesktop], canCaptureScreen: Bool, canControl: Bool, supportsVirtualDesktop: Bool) {
        self.desktops = desktops
        self.canCaptureScreen = canCaptureScreen
        self.canControl = canControl
        self.supportsVirtualDesktop = supportsVirtualDesktop
    }

    enum CodingKeys: String, CodingKey {
        case desktops
        case canCaptureScreen = "can_capture_screen"
        case canControl = "can_control"
        case supportsVirtualDesktop = "supports_virtual_desktop"
    }
}

/// The parameters of `mobile.remote_desktop.start`.
public struct RemoteDesktopStartRequest: Codable, Sendable, Equatable {
    public var desktopID: String
    /// The largest picture the phone wants, in pixels (the Mac scales down to fit).
    public var maxPixelWidth: Int
    public var maxPixelHeight: Int
    /// The frame rate cap.
    public var maxFramesPerSecond: Int
    /// For a virtual desktop: the size to create it at, in points (HiDPI, so pixels are twice this).
    public var virtualPointWidth: Int?
    public var virtualPointHeight: Int?

    public init(desktopID: String, maxPixelWidth: Int, maxPixelHeight: Int, maxFramesPerSecond: Int,
                virtualPointWidth: Int? = nil, virtualPointHeight: Int? = nil) {
        self.desktopID = desktopID
        self.maxPixelWidth = maxPixelWidth
        self.maxPixelHeight = maxPixelHeight
        self.maxFramesPerSecond = maxFramesPerSecond
        self.virtualPointWidth = virtualPointWidth
        self.virtualPointHeight = virtualPointHeight
    }

    enum CodingKeys: String, CodingKey {
        case desktopID = "desktop_id"
        case maxPixelWidth = "max_pixel_width"
        case maxPixelHeight = "max_pixel_height"
        case maxFramesPerSecond = "max_fps"
        case virtualPointWidth = "virtual_point_width"
        case virtualPointHeight = "virtual_point_height"
    }
}

/// The reply to `mobile.remote_desktop.start`.
public struct RemoteDesktopStartReply: Codable, Sendable, Equatable {
    public var sessionID: String
    public var desktopID: String
    /// The size of the encoded picture.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The Mac's UDP port for ``RemoteDesktopDatagram`` traffic, or `nil` when it has none.
    public var udpPort: Int?
    /// Names this stream inside every datagram header.
    public var sessionTag: UInt32
    /// The 16-byte token the phone's hello carries, base64.
    public var tokenBase64: String
    /// The 32-byte ChaCha20-Poly1305 datagram key, base64. Sent only over the
    /// paired connection, which is itself encrypted.
    public var keyBase64: String

    public init(sessionID: String, desktopID: String, pixelWidth: Int, pixelHeight: Int, udpPort: Int?,
                sessionTag: UInt32, tokenBase64: String, keyBase64: String) {
        self.sessionID = sessionID
        self.desktopID = desktopID
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.udpPort = udpPort
        self.sessionTag = sessionTag
        self.tokenBase64 = tokenBase64
        self.keyBase64 = keyBase64
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case desktopID = "desktop_id"
        case pixelWidth = "pixel_width"
        case pixelHeight = "pixel_height"
        case udpPort = "udp_port"
        case sessionTag = "session_tag"
        case tokenBase64 = "token_b64"
        case keyBase64 = "key_b64"
    }
}

/// A mouse button.
public enum RemoteDesktopMouseButton: String, Codable, Sendable, Equatable {
    case left
    case right
}

/// Modifier keys held with a key event, as a bit set.
public struct RemoteDesktopModifiers: OptionSet, Codable, Sendable, Equatable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
}

/// One input event from the phone. Positions are fractions of the desktop
/// (0...1 on each axis), so they do not depend on the encoded picture's size.
public enum RemoteDesktopInputEvent: Codable, Sendable, Equatable {
    /// Moves the pointer (dragging when a button is down).
    case pointerMove(x: Double, y: Double)
    /// Presses or releases a button at a position.
    case pointerButton(button: RemoteDesktopMouseButton, isDown: Bool, x: Double, y: Double, clickCount: Int)
    /// Scrolls by a number of pixels (positive `dy` scrolls content up, as a finger moving up does).
    case scroll(dx: Double, dy: Double)
    /// Presses or releases a key by its macOS virtual key code.
    case key(keyCode: Int, isDown: Bool, modifiers: RemoteDesktopModifiers)
    /// Types text as-is (used for anything the phone's keyboard produced, including composed CJK text).
    case text(String)

    private enum CodingKeys: String, CodingKey {
        case type, x, y, button, down, clicks, dx, dy, code, mods, text
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "move":
            self = .pointerMove(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y))
        case "button":
            self = .pointerButton(
                button: try c.decode(RemoteDesktopMouseButton.self, forKey: .button),
                isDown: try c.decode(Bool.self, forKey: .down),
                x: try c.decode(Double.self, forKey: .x),
                y: try c.decode(Double.self, forKey: .y),
                clickCount: try c.decodeIfPresent(Int.self, forKey: .clicks) ?? 1
            )
        case "scroll":
            self = .scroll(dx: try c.decode(Double.self, forKey: .dx), dy: try c.decode(Double.self, forKey: .dy))
        case "key":
            self = .key(
                keyCode: try c.decode(Int.self, forKey: .code),
                isDown: try c.decode(Bool.self, forKey: .down),
                modifiers: RemoteDesktopModifiers(rawValue: try c.decodeIfPresent(Int.self, forKey: .mods) ?? 0)
            )
        case "text":
            self = .text(try c.decode(String.self, forKey: .text))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown input type \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .pointerMove(x, y):
            try c.encode("move", forKey: .type)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
        case let .pointerButton(button, isDown, x, y, clickCount):
            try c.encode("button", forKey: .type)
            try c.encode(button, forKey: .button)
            try c.encode(isDown, forKey: .down)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
            try c.encode(clickCount, forKey: .clicks)
        case let .scroll(dx, dy):
            try c.encode("scroll", forKey: .type)
            try c.encode(dx, forKey: .dx)
            try c.encode(dy, forKey: .dy)
        case let .key(keyCode, isDown, modifiers):
            try c.encode("key", forKey: .type)
            try c.encode(keyCode, forKey: .code)
            try c.encode(isDown, forKey: .down)
            try c.encode(modifiers.rawValue, forKey: .mods)
        case let .text(text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        }
    }
}

/// The parameters of `mobile.remote_desktop.input`.
public struct RemoteDesktopInputRequest: Codable, Sendable, Equatable {
    public var sessionID: String
    public var events: [RemoteDesktopInputEvent]

    public init(sessionID: String, events: [RemoteDesktopInputEvent]) {
        self.sessionID = sessionID
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case events
    }
}

/// One access unit carried as an RPC event (the fallback when UDP does not connect).
public struct RemoteDesktopFrameEvent: Codable, Sendable, Equatable {
    public var sessionID: String
    public var frameNumber: UInt32
    public var isKeyframe: Bool
    public var captureMicros: UInt64
    /// The AVCC access unit (see ``RemoteDesktopAccessUnit``), base64.
    public var dataBase64: String

    public init(sessionID: String, frameNumber: UInt32, isKeyframe: Bool, captureMicros: UInt64, dataBase64: String) {
        self.sessionID = sessionID
        self.frameNumber = frameNumber
        self.isKeyframe = isKeyframe
        self.captureMicros = captureMicros
        self.dataBase64 = dataBase64
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case frameNumber = "frame"
        case isKeyframe = "key"
        case captureMicros = "capture_us"
        case dataBase64 = "data_b64"
    }
}

/// A change in a stream's state, pushed on ``RemoteDesktopMobileWire/stateTopic``.
public struct RemoteDesktopStateEvent: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// The picture size changed (for example the display's resolution).
        case resized
        /// The Mac ended the stream; `reason` says why.
        case ended
    }

    public var sessionID: String
    public var state: State
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// `stopped_on_mac`, `capture_failed`, `permission_denied`, `display_gone`.
    public var reason: String?

    public init(sessionID: String, state: State, pixelWidth: Int? = nil, pixelHeight: Int? = nil, reason: String? = nil) {
        self.sessionID = sessionID
        self.state = state
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case state
        case pixelWidth = "pixel_width"
        case pixelHeight = "pixel_height"
        case reason
    }
}
