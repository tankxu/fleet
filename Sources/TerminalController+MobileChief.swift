import CMUXMobileCore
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
            guard let text = v2RawString(params, "text")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return .err(code: "invalid_params", message: "text is required", data: nil)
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
            service.send(text)
            return .ok(["queued": true])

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

        case ChiefMobileWire.stopMethod:
            service.stop()
            return .ok(["stopped": true])

        default:
            return .err(code: "method_not_found", message: "Unknown mobile method", data: ["method": method])
        }
    }
}
