import CMUXMobileCore
import CmuxChief
import Foundation

/// `mobile.chief.*` RPC handlers: Chief's chat for paired phones.
///
/// The phone reads the chat with `mobile.chief.snapshot` and follows it on
/// the `chief.changed` topic (``ChiefMobileBridge``). Sending, answering an
/// approval card and Stop go through the same `ChiefService` calls as the
/// Chief window, so a message from the phone behaves exactly like one typed
/// on the Mac. None of these calls shows or focuses the Chief window.
extension TerminalController {
    func v2MobileChiefDispatch(method: String, params: [String: Any]) -> V2CallResult {
        let bridge = ChiefMobileBridge.shared
        bridge.start()
        let service = ChiefService.shared
        switch method {
        case ChiefMobileWire.snapshotMethod:
            let requested = v2Int(params, "limit") ?? ChiefMobileWire.snapshotRowLimit
            let limit = min(max(requested, 1), ChiefMobileWire.snapshotRowLimit)
            do {
                return .ok(try bridge.snapshotPayload(limit: limit))
            } catch {
                return .err(code: "encode_error", message: "Chief snapshot could not be encoded", data: nil)
            }

        case ChiefMobileWire.sendMethod:
            let text = v2RawString(params, "text")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let attachmentIDs = params["attachment_ids"] as? [String] ?? []
            guard !text.isEmpty || !attachmentIDs.isEmpty else {
                return .err(code: "invalid_params", message: "text or attachment_ids is required", data: nil)
            }
            // `choice_entry_id` marks a tapped choice button: record the pick on
            // that reply (its buttons close on every device) and send the option,
            // the same path as a click in the Mac's Chief window.
            if let rawID = v2RawString(params, "choice_entry_id"), let entryID = UUID(uuidString: rawID) {
                guard service.entries.contains(where: { $0.id == entryID && $0.kind == .chief && $0.choice == nil }) else {
                    return .err(code: "choice_closed", message: "That reply's choices were already answered", data: nil)
                }
                service.choose(entryID: entryID, option: text)
                return .ok(["queued": true, "chosen": true])
            }
            let attachments = attachmentIDs.compactMap { service.takeUploadedAttachment(id: $0) }
            guard attachments.count == attachmentIDs.count else {
                return .err(code: "attachment_missing", message: "An attachment was not uploaded (or already sent)", data: nil)
            }
            service.send(text, attachments: attachments)
            return .ok(["queued": true])

        case ChiefMobileWire.uploadMethod:
            guard let uploadID = v2RawString(params, "upload_id"),
                  let encoded = v2RawString(params, "data_b64"),
                  let data = Data(base64Encoded: encoded) else {
                return .err(code: "invalid_params", message: "upload_id and data_b64 are required", data: nil)
            }
            let offset = Int64(v2Int(params, "offset") ?? 0)
            let final = params["final"] as? Bool ?? false
            let name = v2RawString(params, "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            do {
                let result = try service.receiveUploadChunk(uploadID: uploadID, offset: offset, data: data,
                                                            final: final, name: name.isEmpty ? "attachment" : name)
                var payload: [String: Any] = ["received": result.received]
                if let attachment = result.attachment {
                    payload["attachment"] = try ChiefMobileWire().jsonObject(ChiefMobileBridge.mobileAttachment(attachment))
                }
                return .ok(payload)
            } catch let error as ChiefAttachmentError {
                return .err(code: "attachment_rejected", message: error.description, data: nil)
            } catch {
                return .err(code: "upload_failed", message: "The upload could not be stored", data: nil)
            }

        case ChiefMobileWire.attachmentThumbnailMethod:
            guard let id = v2RawString(params, "id"), let attachment = service.attachment(id: id) else {
                return .err(code: "not_found", message: "No such attachment", data: nil)
            }
            guard let path = attachment.thumbnailPath,
                  let data = FileManager.default.contents(atPath: path) else {
                return .err(code: "not_found", message: "That attachment has no thumbnail", data: nil)
            }
            return .ok(["data_b64": data.base64EncodedString(), "mime": "image/jpeg"])

        case ChiefMobileWire.answerMethod:
            guard let rawID = v2RawString(params, "entry_id"), let entryID = UUID(uuidString: rawID),
                  let choice = v2RawString(params, "choice")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !choice.isEmpty else {
                return .err(code: "invalid_params", message: "entry_id and choice are required", data: nil)
            }
            guard let entry = service.entries.first(where: { $0.id == entryID }),
                  entry.kind == .approval, entry.status == "pending" else {
                return .err(code: "not_pending", message: "That approval is no longer waiting for an answer", data: nil)
            }
            let offered = entry.options ?? ["Allow", "Deny"]
            guard offered.contains(choice) || ["Allow", "Deny"].contains(choice) else {
                return .err(code: "invalid_params", message: "choice is not one of the card's options", data: nil)
            }
            service.answer(entryID, choice: choice)
            return .ok(["answered": true])

        case ChiefMobileWire.tasksMethod:
            do {
                return .ok(try bridge.tasksPayload())
            } catch {
                return .err(code: "encode_error", message: "Chief tasks could not be encoded", data: nil)
            }

        case ChiefMobileWire.stopMethod:
            service.stop()
            return .ok(["stopped": true])

        default:
            return .err(code: "method_not_found", message: "Unknown mobile method", data: ["method": method])
        }
    }
}
