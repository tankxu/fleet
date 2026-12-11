#if os(iOS)
import CMUXMobileCore
import UIKit

/// A file picked for the next Chief message.
struct ChiefPendingAttachment: Identifiable, Equatable {
    enum State: Equatable {
        /// Sending to the Mac; the fraction sent so far.
        case uploading(Double)
        /// Stored on the Mac, ready to send.
        case uploaded(ChiefMobileAttachment)
        /// Not sent; the reason to show.
        case failed(String)
    }

    let id = UUID()
    let name: String
    let isImage: Bool
    /// A small local preview of a picked photo.
    let preview: UIImage?
    var state: State = .uploading(0)

    /// The stored attachment once the upload finished.
    var uploaded: ChiefMobileAttachment? {
        if case .uploaded(let attachment) = state { attachment } else { nil }
    }
}
#endif
