import CMUXMobileCore
import CmuxRemoteDesktop
import Foundation

/// `mobile.remote_desktop.*` RPC handlers: view and control this Mac's
/// desktops from a paired phone (see ``RemoteDesktopMobileWire``).
///
/// Every stream belongs to the phone connection that started it, so these
/// calls need a live mobile connection; a closed connection stops its streams
/// (``MobileHostService`` calls ``RemoteDesktopHost/connectionClosed(_:)``).
extension TerminalController {
    func v2MobileRemoteDesktopDispatch(
        method: String,
        params: [String: Any],
        connectionID: UUID?
    ) async -> V2CallResult {
        let host = RemoteDesktopHost.shared
        let wire = RemoteDesktopMobileWire()
        if method == RemoteDesktopMobileWire.listMethod {
            return mobileRemoteDesktopEncode(host.list())
        }
        guard let connectionID else {
            return .err(code: "unavailable", message: "Remote desktop requires a mobile connection", data: nil)
        }
        do {
            switch method {
            case RemoteDesktopMobileWire.startMethod:
                let request = try wire.decode(RemoteDesktopStartRequest.self, fromObject: params)
                let reply = try await host.start(request, connectionID: connectionID) { topic, payload in
                    guard let connection = MobileHostConnectionRegistry.shared.connection(id: connectionID) else {
                        return false
                    }
                    return await connection.sendEvent(topic: topic, payload: payload)
                }
                return mobileRemoteDesktopEncode(reply)

            case RemoteDesktopMobileWire.stopMethod:
                guard let sessionID = v2RawString(params, "session_id") else { return mobileRemoteDesktopMissingSession() }
                host.stop(sessionID: sessionID, connectionID: connectionID)
                return .ok(["stopped": true])

            case RemoteDesktopMobileWire.inputMethod:
                let request = try wire.decode(RemoteDesktopInputRequest.self, fromObject: params)
                try host.input(request, connectionID: connectionID)
                return .ok(["ok": true])

            case RemoteDesktopMobileWire.keyframeMethod:
                guard let sessionID = v2RawString(params, "session_id") else { return mobileRemoteDesktopMissingSession() }
                try host.requestKeyframe(sessionID: sessionID, connectionID: connectionID)
                return .ok(["ok": true])

            case RemoteDesktopMobileWire.useEventsMethod:
                guard let sessionID = v2RawString(params, "session_id") else { return mobileRemoteDesktopMissingSession() }
                try host.useEvents(sessionID: sessionID, connectionID: connectionID)
                return .ok(["ok": true])

            case RemoteDesktopMobileWire.frameAckMethod:
                guard let sessionID = v2RawString(params, "session_id"), let frame = v2Int(params, "frame") else {
                    return mobileRemoteDesktopMissingSession()
                }
                try host.ackFrame(sessionID: sessionID, frame: UInt32(truncatingIfNeeded: frame), connectionID: connectionID)
                return .ok(["ok": true])

            default:
                return .err(code: "method_not_found", message: "Unknown mobile method", data: ["method": method])
            }
        } catch let error as RemoteDesktopHostError {
            return .err(code: error.code, message: error.message, data: nil)
        } catch is DecodingError {
            return .err(code: "invalid_params", message: "Invalid remote desktop parameters", data: nil)
        } catch {
            return .err(code: "internal_error", message: "Remote desktop request failed", data: nil)
        }
    }

    private func mobileRemoteDesktopEncode<Value: Encodable>(_ value: Value) -> V2CallResult {
        guard let object = try? RemoteDesktopMobileWire().jsonObject(value) else {
            return .err(code: "encode_error", message: "Remote desktop reply could not be encoded", data: nil)
        }
        return .ok(object)
    }

    private func mobileRemoteDesktopMissingSession() -> V2CallResult {
        .err(code: "invalid_params", message: "session_id is required", data: nil)
    }
}
