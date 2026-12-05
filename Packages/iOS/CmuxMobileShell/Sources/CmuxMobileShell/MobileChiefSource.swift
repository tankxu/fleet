public import CMUXMobileCore
internal import CmuxMobileRPC
public import Foundation

/// Chief's chat on the connected Mac, over the mobile RPC.
///
/// Reads with `mobile.chief.snapshot`, follows the `chief.changed` event
/// topic, and sends messages, approval answers and Stop. One source is bound
/// to one connection; make a new one (``MobileShellComposite/makeChiefSource()``)
/// after a reconnect.
public actor MobileChiefSource {
    private let client: MobileCoreRPCClient
    private let wire = ChiefMobileWire()
    private static let requestTimeoutNanoseconds: UInt64 = 15_000_000_000

    init(client: MobileCoreRPCClient) {
        self.client = client
    }

    /// Pulls the current chat.
    ///
    /// - Returns: The newest rows plus the running flag and draft.
    /// - Throws: When the request fails or the Mac's reply does not decode.
    public func snapshot() async throws -> ChiefMobileSnapshot {
        let result = try await request(
            ChiefMobileWire.snapshotMethod,
            ["limit": ChiefMobileWire.snapshotRowLimit]
        )
        return try wire.decode(ChiefMobileSnapshot.self, from: result)
    }

    /// Sends the user's message to Chief (queued on the Mac while a turn runs).
    ///
    /// - Parameters:
    ///   - text: The message.
    ///   - choiceEntryID: The reply whose choice button produced `text`, if any.
    /// - Throws: When the request fails.
    public func send(_ text: String, choiceEntryID: String? = nil) async throws {
        var params: [String: Any] = ["text": text]
        if let choiceEntryID { params["choice_entry_id"] = choiceEntryID }
        _ = try await request(ChiefMobileWire.sendMethod, params)
    }

    /// Answers a pending approval card.
    ///
    /// - Parameters:
    ///   - entryID: The approval row's id.
    ///   - choice: One of the card's options (`Allow`, `Deny`, an Always Allow option).
    /// - Throws: When the request fails or the card is no longer pending.
    public func answer(entryID: String, choice: String) async throws {
        _ = try await request(ChiefMobileWire.answerMethod, ["entry_id": entryID, "choice": choice])
    }

    /// Stops Chief's running turn.
    ///
    /// - Throws: When the request fails.
    public func stop() async throws {
        _ = try await request(ChiefMobileWire.stopMethod, [:])
    }

    /// Opens the live stream of chat changes.
    ///
    /// The stream finishes when the connection drops or the subscribe
    /// handshake fails; cancelling iteration withdraws the subscription.
    ///
    /// - Returns: Changes in delivery order.
    public func changes() async -> AsyncStream<ChiefMobileChange> {
        let envelopes = await client.subscribe(to: [ChiefMobileWire.changedTopic])
        let client = self.client
        let wire = self.wire
        let streamID = UUID().uuidString
        return AsyncStream { continuation in
            let pump = Task {
                do {
                    // Register after the local listener exists so no frame is missed.
                    let subscribe = try MobileCoreRPCClient.requestData(
                        method: "mobile.events.subscribe",
                        params: ["topics": [ChiefMobileWire.changedTopic], "stream_id": streamID]
                    )
                    _ = try await client.sendRequest(subscribe)
                } catch {
                    continuation.finish()
                    return
                }
                for await envelope in envelopes {
                    guard envelope.topic == ChiefMobileWire.changedTopic,
                          let payload = envelope.payloadJSON,
                          let change = try? wire.decode(ChiefMobileChange.self, from: payload) else { continue }
                    continuation.yield(change)
                }
                continuation.finish()
            }
            continuation.onTermination = { reason in
                pump.cancel()
                // Only a consumer cancel withdraws the registration; a finished
                // stream means the connection is gone with its registration.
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

    private func request(_ method: String, _ params: [String: Any]) async throws -> Data {
        let data = try MobileCoreRPCClient.requestData(method: method, params: params)
        return try await client.sendRequest(data, timeoutNanoseconds: Self.requestTimeoutNanoseconds)
    }
}
