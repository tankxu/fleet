import AppKit
import CMUXMobileCore
import CoreGraphics
import Foundation

/// A refusal the RPC layer turns into an error reply.
public struct RemoteDesktopHostError: Error, Equatable {
    /// `invalid_params`, `not_found`, `permission_denied`, `unsupported`, `start_failed`.
    public let code: String
    public let message: String

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

/// Everything remote desktop does on the Mac, for the mobile RPC to call.
///
/// Streams belong to one phone connection; when that connection closes, its
/// streams stop, and a virtual display nobody views any more is removed.
@MainActor
public final class RemoteDesktopHost {
    public static let shared = RemoteDesktopHost()

    /// Pushes an RPC event to a phone connection; returns whether it was admitted.
    public typealias EventSender = @Sendable (String, [String: Any]) async -> Bool

    public static let mainDesktopID = "main"
    public static let virtualDesktopID = "virtual"

    private let permissions = RemoteDesktopPermissions()
    private let endpoint = RemoteDesktopUDPEndpoint()
    private var streams: [String: RemoteDesktopStream] = [:]
    private var virtualDisplay: RemoteDesktopVirtualDisplay?
    /// Each desktop's last picture from its latest stream (JPEG), for the phone's cards.
    private var thumbnails: [String: Data] = [:]
    private let indicator = RemoteDesktopIndicator()

    private init() {
        indicator.onDisconnect = { [weak self] in self?.stopAll(reason: "stopped_on_mac") }
    }

    // MARK: RPC entry points

    public func list() -> RemoteDesktopMobileList {
        let streamingIDs = Set(streams.values.map(\.desktopID))
        let main = CGMainDisplayID()
        let mainSize = RemoteDesktopCapturer.pixelSize(of: main)
        var desktops = [
            RemoteDesktopMobileDesktop(
                id: Self.mainDesktopID, kind: .main, name: Self.displayName(main),
                pixelWidth: mainSize.width, pixelHeight: mainSize.height,
                isStreaming: streamingIDs.contains(Self.mainDesktopID),
                thumbnailBase64: thumbnails[Self.mainDesktopID]?.base64EncodedString()
            ),
        ]
        if RemoteDesktopVirtualDisplay.isSupported {
            let size = virtualDisplay?.pixelSize ?? (0, 0)
            desktops.append(RemoteDesktopMobileDesktop(
                id: Self.virtualDesktopID, kind: .virtual, name: RemoteDesktopText.virtualDisplayName,
                pixelWidth: size.0, pixelHeight: size.1,
                isStreaming: streamingIDs.contains(Self.virtualDesktopID),
                thumbnailBase64: thumbnails[Self.virtualDesktopID]?.base64EncodedString()
            ))
        }
        let canCapture = permissions.canCaptureScreen
        let canControl = permissions.canControl
        // A phone looking at the list is the moment to ask: the prompts add
        // Fleet (with its current signature) to the System Settings lists.
        if !canCapture { permissions.requestScreenCapture() }
        if !canControl { permissions.requestControl() }
        return RemoteDesktopMobileList(
            desktops: desktops,
            canCaptureScreen: canCapture,
            canControl: canControl,
            supportsVirtualDesktop: RemoteDesktopVirtualDisplay.isSupported
        )
    }

    public func start(_ request: RemoteDesktopStartRequest, connectionID: UUID,
                      sendEvent: @escaping EventSender) async throws -> RemoteDesktopStartReply {
        guard permissions.canCaptureScreen else {
            permissions.requestScreenCapture()
            throw RemoteDesktopHostError("permission_denied", "Allow Fleet to record the screen in System Settings on the Mac.")
        }
        if !permissions.canControl { permissions.requestControl() }

        // One viewer per desktop: a new start replaces an older stream of it.
        for (id, stream) in streams where stream.desktopID == request.desktopID {
            endStream(id, reason: "taken_over", notify: true)
        }

        let displayID: CGDirectDisplayID
        let source: (width: Int, height: Int)
        switch request.desktopID {
        case Self.mainDesktopID:
            displayID = CGMainDisplayID()
            source = RemoteDesktopCapturer.pixelSize(of: displayID)
        case Self.virtualDesktopID:
            displayID = try ensureVirtualDisplay(request)
            // A display added a moment ago can still report no mode (0 × 0),
            // which would size the stream to a few pixels; use the size Fleet
            // created it with.
            source = virtualDisplay?.pixelSize ?? RemoteDesktopCapturer.pixelSize(of: displayID)
        default:
            throw RemoteDesktopHostError("not_found", "No such desktop.")
        }
        guard source.width > 0, source.height > 0 else {
            throw RemoteDesktopHostError("start_failed", "The Mac could not start capturing that desktop.")
        }

        let size = RemoteDesktopCapturer.fitted(
            width: source.width, height: source.height,
            maxWidth: min(max(request.maxPixelWidth, 320), 3840),
            maxHeight: min(max(request.maxPixelHeight, 240), 2400)
        )
        let sessionID = UUID().uuidString.lowercased()
        let stream = RemoteDesktopStream(
            sessionID: sessionID,
            sessionTag: UInt32.random(in: 1...UInt32.max),
            desktopID: request.desktopID,
            connectionID: connectionID,
            displayID: displayID,
            width: size.width,
            height: size.height,
            framesPerSecond: min(max(request.maxFramesPerSecond, 10), 60)
        )
        stream.sendEvent = sendEvent
        stream.onEnded = { [weak self] reason in
            Task { @MainActor in self?.endStream(sessionID, reason: reason, notify: true) }
        }
        streams[sessionID] = stream
        do {
            try await stream.start()
        } catch {
            endStream(sessionID, reason: "capture_failed", notify: false)
            throw RemoteDesktopHostError("start_failed", "The Mac could not start capturing that desktop.")
        }

        var udpPort: Int?
        do {
            udpPort = try await endpoint.start()
            endpoint.register(tag: stream.sessionTag) { [weak stream] connection, bytes in
                stream?.receive(bytes, from: connection)
            }
        } catch {
            udpPort = nil // The phone falls back to RPC events.
        }
        indicator.update(isVisible: !streams.isEmpty)
        return RemoteDesktopStartReply(
            sessionID: sessionID,
            desktopID: request.desktopID,
            pixelWidth: size.width,
            pixelHeight: size.height,
            udpPort: udpPort,
            sessionTag: stream.sessionTag,
            tokenBase64: stream.token.base64EncodedString(),
            keyBase64: stream.keyData.base64EncodedString()
        )
    }

    public func stop(sessionID: String, connectionID: UUID) {
        guard let stream = streams[sessionID], stream.connectionID == connectionID else { return }
        endStream(sessionID, reason: "stopped", notify: false)
    }

    public func input(_ request: RemoteDesktopInputRequest, connectionID: UUID) throws {
        let stream = try owned(request.sessionID, connectionID: connectionID)
        guard permissions.canControl else {
            permissions.requestControl()
            throw RemoteDesktopHostError("permission_denied", "Allow Fleet to control the Mac in System Settings → Accessibility.")
        }
        stream.inject(request.events)
    }

    public func requestKeyframe(sessionID: String, connectionID: UUID) throws {
        try owned(sessionID, connectionID: connectionID).requestKeyframe()
    }

    public func useEvents(sessionID: String, connectionID: UUID) throws {
        try owned(sessionID, connectionID: connectionID).useEvents()
    }

    public func ackFrame(sessionID: String, frame: UInt32, connectionID: UUID) throws {
        try owned(sessionID, connectionID: connectionID).ackEventFrame(frame)
    }

    /// A phone connection closed: stop its streams.
    public func connectionClosed(_ connectionID: UUID) {
        for (id, stream) in streams where stream.connectionID == connectionID {
            endStream(id, reason: "connection_closed", notify: false)
        }
    }

    // MARK: Internals

    private func owned(_ sessionID: String, connectionID: UUID) throws -> RemoteDesktopStream {
        guard let stream = streams[sessionID], stream.connectionID == connectionID else {
            throw RemoteDesktopHostError("not_found", "That remote desktop session has ended.")
        }
        return stream
    }

    private func ensureVirtualDisplay(_ request: RemoteDesktopStartRequest) throws -> CGDirectDisplayID {
        let width = request.virtualPointWidth ?? 1366
        let height = request.virtualPointHeight ?? 1024
        if let virtualDisplay, virtualDisplay.pointWidth == width, virtualDisplay.pointHeight == height {
            return virtualDisplay.displayID
        }
        virtualDisplay = nil
        do {
            let display = try RemoteDesktopVirtualDisplay(
                name: RemoteDesktopText.virtualDisplayName, pointWidth: width, pointHeight: height
            )
            virtualDisplay = display
            return display.displayID
        } catch {
            throw RemoteDesktopHostError("unsupported", "This Mac could not add a virtual display.")
        }
    }

    private func endStream(_ sessionID: String, reason: String, notify: Bool) {
        guard let stream = streams.removeValue(forKey: sessionID) else { return }
        // Keep its last picture for the phone's card (taken before the capture stops).
        let desktopID = stream.desktopID
        stream.thumbnail { [weak self] data in
            guard let data else { return }
            Task { @MainActor in self?.thumbnails[desktopID] = data }
        }
        stream.stop()
        endpoint.unregister(tag: stream.sessionTag)
        if notify, let sendEvent = stream.sendEvent {
            let event = RemoteDesktopStateEvent(sessionID: sessionID, state: .ended, reason: reason)
            if let payload = try? RemoteDesktopMobileWire().jsonObject(event) as? [String: Any] {
                Task { _ = await sendEvent(RemoteDesktopMobileWire.stateTopic, payload) }
            }
        }
        if !streams.values.contains(where: { $0.desktopID == Self.virtualDesktopID }) {
            virtualDisplay = nil
        }
        indicator.update(isVisible: !streams.isEmpty)
    }

    private func stopAll(reason: String) {
        for id in Array(streams.keys) {
            endStream(id, reason: reason, notify: true)
        }
    }

    private static func displayName(_ displayID: CGDirectDisplayID) -> String {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }?.localizedName ?? Host.current().localizedName ?? "Mac"
    }
}
