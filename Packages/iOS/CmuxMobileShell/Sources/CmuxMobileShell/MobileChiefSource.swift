public import CMUXMobileCore
internal import CmuxMobileRPC
public import Foundation

/// Why an attachment upload failed.
public enum MobileChiefUploadError: Error, Sendable {
    /// The Mac did not store the file; the message is its reason, when it gave one.
    case rejected(String?)
}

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
    public func send(_ text: String, choiceEntryID: String? = nil, attachmentIDs: [String] = []) async throws {
        var params: [String: Any] = ["text": text]
        if let choiceEntryID { params["choice_entry_id"] = choiceEntryID }
        if !attachmentIDs.isEmpty { params["attachment_ids"] = attachmentIDs }
        _ = try await request(ChiefMobileWire.sendMethod, params)
    }

    /// Uploads a file to the Mac in chunks, for a later ``send(_:choiceEntryID:attachmentIDs:)``.
    ///
    /// - Parameters:
    ///   - file: A local file (read chunk by chunk, never whole).
    ///   - name: The name Chief and the chat show.
    ///   - progress: Called with the fraction sent after each chunk.
    /// - Returns: The stored attachment.
    /// - Throws: ``MobileChiefUploadError`` when the Mac refuses it, or when the file or a request fails.
    public func upload(
        file: URL,
        name: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ChiefMobileAttachment {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let total = max(Int64(try handle.seekToEnd()), 1)
        try handle.seek(toOffset: 0)
        let uploadID = UUID().uuidString.lowercased()
        var offset: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: ChiefMobileAttachmentLimits.chunkBytes) ?? Data()
            let isFinal = offset + Int64(chunk.count) >= total || chunk.isEmpty
            let result: Data
            do {
                result = try await request(ChiefMobileWire.uploadMethod, [
                    "upload_id": uploadID,
                    "offset": offset,
                    "data_b64": chunk.base64EncodedString(),
                    "final": isFinal,
                    "name": name,
                ])
            } catch MobileShellConnectionError.rpcError("attachment_rejected", let message) {
                // The Mac's reason (too large, unreadable) is already in the user's language.
                throw MobileChiefUploadError.rejected(message)
            }
            offset += Int64(chunk.count)
            progress?(min(1, Double(offset) / Double(total)))
            guard isFinal else { continue }
            guard let object = try JSONSerialization.jsonObject(with: result) as? [String: Any],
                  let attachment = object["attachment"] else {
                throw MobileChiefUploadError.rejected(nil)
            }
            return try wire.decode(ChiefMobileAttachment.self,
                                   from: JSONSerialization.data(withJSONObject: attachment))
        }
    }

    /// Fetches an image attachment's thumbnail (a small JPEG).
    public func thumbnail(id: String) async throws -> Data {
        let result = try await request(ChiefMobileWire.attachmentThumbnailMethod, ["id": id])
        guard let object = try JSONSerialization.jsonObject(with: result) as? [String: Any],
              let encoded = object["data_b64"] as? String,
              let data = Data(base64Encoded: encoded) else {
            throw MobileChiefUploadError.rejected(nil)
        }
        return data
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

    /// Pulls Chief's task list (Macs with ``ChiefMobileWire/tasksCapability``).
    public func tasks() async throws -> ChiefMobileTaskList {
        let result = try await request(ChiefMobileWire.tasksMethod, [:])
        return try wire.decode(ChiefMobileTaskList.self, from: result)
    }

    /// Opens the live stream of task lists: the whole list again after every change.
    public func taskChanges() async -> AsyncStream<ChiefMobileTaskList> {
        await events(topic: ChiefMobileWire.tasksChangedTopic, as: ChiefMobileTaskList.self)
    }

    /// Opens the live stream of chat changes.
    ///
    /// The stream finishes when the connection drops or the subscribe
    /// handshake fails; cancelling iteration withdraws the subscription.
    ///
    /// - Returns: Changes in delivery order.
    public func changes() async -> AsyncStream<ChiefMobileChange> {
        await events(topic: ChiefMobileWire.changedTopic, as: ChiefMobileChange.self)
    }

    /// Subscribes to one event topic and decodes its payloads.
    private func events<Value: Decodable & Sendable>(topic: String, as type: Value.Type) async -> AsyncStream<Value> {
        let envelopes = await client.subscribe(to: [topic])
        let client = self.client
        let wire = self.wire
        let streamID = UUID().uuidString
        return AsyncStream { continuation in
            let pump = Task {
                do {
                    // Register after the local listener exists so no frame is missed.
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
