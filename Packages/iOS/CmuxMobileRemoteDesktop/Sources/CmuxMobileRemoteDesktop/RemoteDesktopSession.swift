public import CMUXMobileCore
import CmuxMobileSupport
public import Foundation
public import Observation

/// One viewing session of one desktop: starts the stream on the Mac, carries
/// video over UDP (or RPC events when UDP cannot get through), and sends input.
@MainActor
@Observable
public final class RemoteDesktopSession {
    public enum Phase: Equatable, Sendable {
        case starting
        case streaming
        /// Could not start; the message is for the user.
        case failed(String)
        /// The stream ended; the message is for the user, `nil` when the phone ended it.
        case ended(String?)
    }

    /// How video is getting here.
    public enum Transport: Equatable, Sendable {
        case none
        /// Encrypted UDP datagrams straight from the Mac.
        case direct
        /// Frames inside the paired RPC connection (slower; used when UDP is blocked).
        case relayed
    }

    public let desktop: RemoteDesktopMobileDesktop
    public private(set) var phase: Phase = .starting
    public private(set) var transport: Transport = .none
    /// The picture's size in pixels.
    public private(set) var pixelWidth: Int
    public private(set) var pixelHeight: Int

    /// Receives each access unit, in order; set by the video view.
    @ObservationIgnored var onAccessUnit: ((Data) -> Void)?

    private let controller: any RemoteDesktopControlling
    private let network: RemoteDesktopNetwork
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var receiver: RemoteDesktopVideoReceiver?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var pendingInput: [RemoteDesktopInputEvent] = []
    @ObservationIgnored private var isSendingInput = false
    @ObservationIgnored private var lastKeyframeRequest = ContinuousClock.now - .seconds(10)

    public init(desktop: RemoteDesktopMobileDesktop, controller: any RemoteDesktopControlling, network: RemoteDesktopNetwork) {
        self.desktop = desktop
        self.controller = controller
        self.network = network
        pixelWidth = max(desktop.pixelWidth, 1)
        pixelHeight = max(desktop.pixelHeight, 1)
    }

    /// Starts the stream.
    ///
    /// - Parameters:
    ///   - maxPixelWidth: The largest picture worth sending (the phone's screen in pixels).
    ///   - maxPixelHeight: See `maxPixelWidth`.
    ///   - virtualPointWidth: For a virtual desktop, the size in points it is created at.
    ///   - virtualPointHeight: See `virtualPointWidth`.
    public func start(maxPixelWidth: Int, maxPixelHeight: Int, virtualPointWidth: Int?, virtualPointHeight: Int?) async {
        guard sessionID == nil else { return }
        phase = .starting
        // Subscribe before starting so no early frame or state change is missed.
        let frames = await controller.frameEvents()
        let states = await controller.stateEvents()
        let reply: RemoteDesktopStartReply
        do {
            reply = try await controller.start(RemoteDesktopStartRequest(
                desktopID: desktop.id,
                maxPixelWidth: maxPixelWidth,
                maxPixelHeight: maxPixelHeight,
                maxFramesPerSecond: 60,
                virtualPointWidth: virtualPointWidth,
                virtualPointHeight: virtualPointHeight
            ))
        } catch {
            phase = .failed(Self.message(for: error))
            return
        }
        sessionID = reply.sessionID
        pixelWidth = max(reply.pixelWidth, 1)
        pixelHeight = max(reply.pixelHeight, 1)
        tasks.append(Task { [weak self] in
            for await state in states {
                self?.handle(state)
            }
        })

        if await connectDirect(reply) {
            transport = .direct
        } else {
            do {
                try await controller.useEvents(sessionID: reply.sessionID)
            } catch {
                phase = .failed(Self.message(for: error))
                await stop()
                return
            }
            transport = .relayed
            tasks.append(Task { [weak self] in
                for await frame in frames {
                    self?.handleRelayed(frame)
                }
            })
        }
        if phase == .starting {
            phase = .streaming
        }
    }

    /// Ends the stream. The Mac removes a virtual desktop nobody is watching.
    public func stop() async {
        for task in tasks { task.cancel() }
        tasks.removeAll()
        if let receiver {
            await receiver.close()
        }
        receiver = nil
        if let sessionID {
            self.sessionID = nil
            await controller.stop(sessionID: sessionID)
        }
        if case .failed = phase { return }
        if case .ended = phase { return }
        phase = .ended(nil)
    }

    /// Queues input. Pointer moves are coalesced so a slow link never falls behind the finger.
    public func send(_ events: [RemoteDesktopInputEvent]) {
        guard sessionID != nil, !events.isEmpty else { return }
        for event in events {
            if case .pointerMove = event, case .pointerMove? = pendingInput.last {
                pendingInput[pendingInput.count - 1] = event
            } else {
                pendingInput.append(event)
            }
        }
        guard !isSendingInput else { return }
        isSendingInput = true
        Task { [weak self] in await self?.drainInput() }
    }

    /// Asks the Mac for a fresh keyframe (the decoder lost its place).
    public func requestKeyframe() {
        let now = ContinuousClock.now
        guard now - lastKeyframeRequest > .milliseconds(300), let sessionID else { return }
        lastKeyframeRequest = now
        if let receiver {
            Task { await receiver.requestKeyframe() }
        } else {
            Task { [controller] in await controller.requestKeyframe(sessionID: sessionID) }
        }
    }

    // MARK: Private

    private func drainInput() async {
        while let sessionID, !pendingInput.isEmpty {
            let batch = pendingInput
            pendingInput.removeAll()
            do {
                try await controller.send(batch, sessionID: sessionID)
            } catch {
                // Input is best effort; the stream's own state reports real failures.
            }
        }
        isSendingInput = false
    }

    private func connectDirect(_ reply: RemoteDesktopStartReply) async -> Bool {
        guard let port = reply.udpPort, let host = controller.macHost,
              let channel = await RemoteDesktopDatagramDialer(network: network).open(host: host, port: port) else {
            return false
        }
        guard let receiver = RemoteDesktopVideoReceiver(channel: channel, reply: reply) else {
            channel.close()
            return false
        }
        guard await receiver.connect() else {
            await receiver.close()
            return false
        }
        self.receiver = receiver
        tasks.append(Task { [weak self] in
            for await event in receiver.events {
                switch event {
                case let .frame(frame):
                    self?.onAccessUnit?(frame.data)
                case .closed:
                    await self?.directPathClosed()
                    return
                }
            }
        })
        return true
    }

    /// The UDP path died mid-stream (for example the phone changed networks):
    /// keep the session and continue over RPC events.
    private func directPathClosed() async {
        guard let sessionID, phase == .streaming || phase == .starting else { return }
        receiver = nil
        let frames = await controller.frameEvents()
        do {
            try await controller.useEvents(sessionID: sessionID)
        } catch {
            phase = .ended(Self.message(for: error))
            await stop()
            return
        }
        transport = .relayed
        tasks.append(Task { [weak self] in
            for await frame in frames {
                self?.handleRelayed(frame)
            }
        })
    }

    private func handleRelayed(_ frame: RemoteDesktopFrameEvent) {
        guard frame.sessionID == sessionID, let data = Data(base64Encoded: frame.dataBase64) else { return }
        onAccessUnit?(data)
        Task { [controller] in await controller.ackFrame(frame.frameNumber, sessionID: frame.sessionID) }
    }

    private func handle(_ state: RemoteDesktopStateEvent) {
        guard state.sessionID == sessionID else { return }
        switch state.state {
        case .resized:
            if let width = state.pixelWidth, let height = state.pixelHeight, width > 0, height > 0 {
                pixelWidth = width
                pixelHeight = height
            }
        case .ended:
            phase = .ended(Self.message(forReason: state.reason))
            Task { [weak self] in await self?.stop() }
        }
    }

    static func message(for error: any Error) -> String {
        if let refused = error as? RemoteDesktopControlError {
            switch refused.code {
            case "permission_denied":
                return L10n.string("mobile.remoteDesktop.ended.permission", defaultValue: "The Mac needs Screen Recording and Accessibility permission for Fleet.")
            case "unsupported":
                return L10n.string("mobile.remoteDesktop.error.virtualUnsupported", defaultValue: "This Mac couldn't add a virtual display.")
            case "not_found":
                return L10n.string("mobile.remoteDesktop.error.notFound", defaultValue: "That desktop is no longer available.")
            case "start_failed":
                return L10n.string("mobile.remoteDesktop.error.startFailed", defaultValue: "Couldn't start the remote desktop.")
            default:
                if !refused.message.isEmpty { return refused.message }
            }
        }
        if let described = (error as? any LocalizedError)?.errorDescription, !described.isEmpty {
            return described
        }
        return L10n.string("mobile.remoteDesktop.error.startFailed", defaultValue: "Couldn't start the remote desktop.")
    }

    static func message(forReason reason: String?) -> String {
        switch reason {
        case "permission_denied":
            L10n.string("mobile.remoteDesktop.ended.permission", defaultValue: "The Mac needs Screen Recording and Accessibility permission for Fleet.")
        case "display_gone":
            L10n.string("mobile.remoteDesktop.ended.displayGone", defaultValue: "The display was disconnected.")
        case "taken_over":
            L10n.string("mobile.remoteDesktop.ended.takenOver", defaultValue: "Another device is now viewing this desktop.")
        case "timeout":
            L10n.string("mobile.remoteDesktop.ended.timeout", defaultValue: "The connection to the Mac was lost.")
        case "capture_failed":
            L10n.string("mobile.remoteDesktop.ended.captureFailed", defaultValue: "The Mac stopped capturing the screen.")
        default:
            L10n.string("mobile.remoteDesktop.ended.stoppedOnMac", defaultValue: "The session was ended on the Mac.")
        }
    }
}
