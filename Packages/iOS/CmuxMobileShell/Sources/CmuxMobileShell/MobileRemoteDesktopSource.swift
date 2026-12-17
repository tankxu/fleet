public import CMUXMobileCore
public import CmuxMobileRemoteDesktop
internal import CmuxMobileRPC
public import Foundation

/// Remote desktop control on the connected Mac, over the mobile RPC.
///
/// One source is bound to one connection; make a new one
/// (``MobileShellComposite/makeRemoteDesktopSource()``) after a reconnect.
public actor MobileRemoteDesktopSource: RemoteDesktopControlling {
    public nonisolated let macHost: String?
    private let client: MobileCoreRPCClient
    private let wire = RemoteDesktopMobileWire()
    private static let requestTimeoutNanoseconds: UInt64 = 15_000_000_000
    /// Input and acks must not queue behind a slow link for long.
    private static let quickTimeoutNanoseconds: UInt64 = 5_000_000_000

    init(client: MobileCoreRPCClient, macHost: String?) {
        self.client = client
        self.macHost = macHost
    }

    public func list() async throws -> RemoteDesktopMobileList {
        try wire.decode(RemoteDesktopMobileList.self, from: await request(RemoteDesktopMobileWire.listMethod, [:]))
    }

    public func start(_ request: RemoteDesktopStartRequest) async throws -> RemoteDesktopStartReply {
        guard let params = try wire.jsonObject(request) as? [String: Any] else {
            throw RemoteDesktopControlError(code: nil, message: "")
        }
        return try wire.decode(
            RemoteDesktopStartReply.self,
            from: await self.request(RemoteDesktopMobileWire.startMethod, params)
        )
    }

    public func stop(sessionID: String) async {
        _ = try? await request(RemoteDesktopMobileWire.stopMethod, ["session_id": sessionID],
                               timeout: Self.quickTimeoutNanoseconds)
    }

    public func send(_ events: [RemoteDesktopInputEvent], sessionID: String) async throws {
        let body = RemoteDesktopInputRequest(sessionID: sessionID, events: events)
        guard let params = try wire.jsonObject(body) as? [String: Any] else { return }
        _ = try await request(RemoteDesktopMobileWire.inputMethod, params, timeout: Self.quickTimeoutNanoseconds)
    }

    public func requestKeyframe(sessionID: String) async {
        _ = try? await request(RemoteDesktopMobileWire.keyframeMethod, ["session_id": sessionID],
                               timeout: Self.quickTimeoutNanoseconds)
    }

    public func useEvents(sessionID: String) async throws {
        _ = try await request(RemoteDesktopMobileWire.useEventsMethod, ["session_id": sessionID])
    }

    public func ackFrame(_ frame: UInt32, sessionID: String) async {
        _ = try? await request(RemoteDesktopMobileWire.frameAckMethod, ["session_id": sessionID, "frame": frame],
                               timeout: Self.quickTimeoutNanoseconds)
    }

    public func frameEvents() async -> AsyncStream<RemoteDesktopFrameEvent> {
        await events(topic: RemoteDesktopMobileWire.frameTopic, as: RemoteDesktopFrameEvent.self)
    }

    public func stateEvents() async -> AsyncStream<RemoteDesktopStateEvent> {
        await events(topic: RemoteDesktopMobileWire.stateTopic, as: RemoteDesktopStateEvent.self)
    }

    /// Subscribes to one event topic and decodes its payloads (the same
    /// handshake as ``MobileChiefSource``).
    private func events<Value: Decodable & Sendable>(topic: String, as type: Value.Type) async -> AsyncStream<Value> {
        let envelopes = await client.subscribe(to: [topic])
        let client = self.client
        let wire = self.wire
        let streamID = UUID().uuidString
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let pump = Task {
                do {
                    let subscribe = try MobileCoreRPCClient.requestData(
                        method: "mobile.events.subscribe",
                        params: ["topics": [topic], "stream_id": streamID]
                    )
                    _ = try await client.sendRequest(subscribe)
                } catch {
                    continuation.finish()
                    return
                }
                for await envelope in envelopes {
                    guard envelope.topic == topic,
                          let payload = envelope.payloadJSON,
                          let value = try? wire.decode(Value.self, from: payload) else { continue }
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { reason in
                pump.cancel()
                guard case .cancelled = reason else { return }
                Task {
                    if let unsubscribe = try? MobileCoreRPCClient.requestData(
                        method: "mobile.events.unsubscribe",
                        params: ["stream_id": streamID]
                    ) {
                        _ = try? await client.sendRequest(unsubscribe)
                    }
                }
            }
        }
    }

    private func request(
        _ method: String,
        _ params: [String: Any],
        timeout: UInt64 = MobileRemoteDesktopSource.requestTimeoutNanoseconds
    ) async throws -> Data {
        let data = try MobileCoreRPCClient.requestData(method: method, params: params)
        do {
            return try await client.sendRequest(data, timeoutNanoseconds: timeout)
        } catch let MobileShellConnectionError.rpcError(code, message) {
            throw RemoteDesktopControlError(code: code, message: message)
        }
    }
}
