#if os(iOS)
import CMUXMobileCore
import Foundation

/// A message sent from the phone, shown in the chat before the Mac's copy arrives.
struct ChiefOutgoingMessage: Identifiable, Equatable {
    /// The row shown meanwhile (a `local-` id, the phone's send time).
    var entry: ChiefMobileEntry
    /// The Mac replied that it took the message, so the next snapshot has it.
    var isAccepted = false

    var id: String { entry.id }
}
#endif
