#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileSupport
import Foundation
import Observation
import UIKit

/// The Chief tab's state: the phone's copy of Chief's chat plus the actions
/// the user can take on it.
///
/// ``run(source:)`` binds the model to one connection: it subscribes to
/// `chief.changed`, pulls a snapshot, and folds changes until the connection
/// drops. Any change the transcript cannot apply triggers another snapshot,
/// so a missed event heals itself.
@MainActor
@Observable
final class ChiefChatModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed
    }

    private(set) var transcript = ChiefMobileTranscript() {
        didSet { dropDeliveredMessages() }
    }
    /// Messages sent from here that Chief's chat does not show yet, shown at
    /// once below it. Each goes when the Mac's copy arrives or the send fails.
    private(set) var outgoing: [ChiefOutgoingMessage] = []
    private(set) var phase: Phase = .loading
    /// A short, localized reason the last action failed; cleared by the next one.
    private(set) var actionError: String?
    private(set) var isSending = false
    /// Approval rows with an answer in flight.
    private(set) var answeringEntryIDs: Set<String> = []
    /// Replies whose choice button the user tapped here (hides the buttons at once).
    private(set) var chosenEntryIDs: Set<String> = []
    /// Files picked for the next message, uploading to the Mac or ready.
    private(set) var pendingAttachments: [ChiefPendingAttachment] = []
    /// Image attachments' thumbnails fetched from the Mac, by attachment id.
    private(set) var thumbnails: [String: UIImage] = [:]
    @ObservationIgnored private var thumbnailRequests: Set<String> = []

    @ObservationIgnored private var source: MobileChiefSource?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var refreshAgain = false

    /// Follows Chief over `source` until its change stream ends.
    func run(source: MobileChiefSource) async {
        self.source = source
        if !transcript.isLoaded { phase = .loading }
        let changes = await source.changes()
        let loader = Task { await self.refresh() }
        defer { loader.cancel() }
        for await change in changes {
            // Stale: the Mac may have relaunched and count from zero again.
            if transcript.apply(change) != .applied {
                requestRefresh()
            }
        }
    }

    /// Drops the connection binding (the Mac went away or lost Chief support).
    func detach() {
        source = nil
    }

    /// Pulls a fresh snapshot (also used by pull-to-refresh and Try Again).
    func refresh() async {
        guard let source else { return }
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            do {
                let snapshot = try await source.snapshot()
                transcript.apply(snapshot)
                // The Mac took these before this snapshot was cut, so it shows them
                // (text matching alone misses an attachment-only message).
                outgoing.removeAll(where: \.isAccepted)
                phase = .ready
            } catch {
                if !transcript.isLoaded { phase = .failed }
            }
        } while refreshAgain && !Task.isCancelled
    }

    /// Sends `text` to Chief. Returns whether the Mac accepted it, so the
    /// composer can keep the text on failure.
    @discardableResult
    func send(_ text: String, choiceEntryID: String? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A choice button sends only its option; typed messages carry the ready attachments.
        let ready = choiceEntryID == nil ? readyAttachments : []
        guard !trimmed.isEmpty || !ready.isEmpty, let source else { return false }
        actionError = nil
        isSending = true
        defer { isSending = false }
        let started = Date()
        let message = ChiefOutgoingMessage(entry: ChiefMobileEntry(
            id: "local-\(UUID().uuidString)", kind: ChiefMobileEntry.Kind.user.rawValue, date: started, text: trimmed,
            attachments: ready.isEmpty ? nil : ready
        ))
        outgoing.append(message)
        do {
            try await source.send(trimmed, choiceEntryID: choiceEntryID, attachmentIDs: ready.map(\.id))
            let sent = Set(ready.map(\.id))
            pendingAttachments.removeAll { $0.uploaded.map { sent.contains($0.id) } ?? false }
            if let index = outgoing.firstIndex(where: { $0.id == message.id }) {
                outgoing[index].isAccepted = true
                // Normally `chief.changed` brings the row first; a missed push heals here.
                requestRefresh()
            }
            return true
        } catch {
            // The reply can be lost or late while the Mac did take the message:
            // only a chat without it counts as a failed send.
            await refresh()
            if transcript.entries.contains(where: {
                $0.knownKind == .user && $0.text == trimmed && $0.date >= started.addingTimeInterval(-5)
            }) {
                let sent = Set(ready.map(\.id))
                pendingAttachments.removeAll { $0.uploaded.map { sent.contains($0.id) } ?? false }
                return true
            }
            outgoing.removeAll { $0.id == message.id }
            actionError = L10n.string("mobile.chief.error.send", defaultValue: "Couldn't send the message to Chief.")
            return false
        }
    }

    // MARK: Attachments

    /// Uploaded attachments the next message sends.
    var readyAttachments: [ChiefMobileAttachment] {
        pendingAttachments.compactMap(\.uploaded)
    }

    /// Whether an attachment is still uploading (the message waits for it).
    var isUploading: Bool {
        pendingAttachments.contains { if case .uploading = $0.state { true } else { false } }
    }

    /// Whether another attachment fits in the message.
    var canAddAttachment: Bool {
        pendingAttachments.count < ChiefMobileAttachmentLimits.maxPerMessage
    }

    /// Adds photos: each is scaled to at most 2000 px, saved as JPEG and uploaded.
    func attachPhotos(_ images: [UIImage]) {
        for image in images where canAddAttachment {
            let name = "Photo \(Self.stamp()).jpg"
            let preview = image.preparingThumbnail(of: CGSize(width: 160, height: 160)) ?? image
            let pending = ChiefPendingAttachment(name: name, isImage: true, preview: preview)
            pendingAttachments.append(pending)
            Task {
                guard let file = Self.writeJPEG(image, maxPixels: ChiefMobileAttachmentLimits.photoMaxPixels) else {
                    self.fail(pending.id, L10n.string("mobile.chief.attachment.unreadable",
                                                      defaultValue: "Couldn't read this item."))
                    return
                }
                await self.upload(pending.id, file: file, name: name, removeAfter: true)
            }
        }
    }

    /// Adds files picked in Files (security-scoped URLs).
    func attachFiles(_ urls: [URL]) {
        for url in urls where canAddAttachment {
            let name = url.lastPathComponent
            let pending = ChiefPendingAttachment(name: name, isImage: false, preview: nil)
            pendingAttachments.append(pending)
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                guard size <= ChiefMobileAttachmentLimits.maxFileBytes else {
                    self.fail(pending.id, L10n.string("mobile.chief.attachment.tooLarge",
                                                      defaultValue: "This file is larger than 100 MB."))
                    return
                }
                await self.upload(pending.id, file: url, name: name, removeAfter: false)
            }
        }
    }

    /// Takes an attachment out of the next message.
    func removeAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// Fetches an image attachment's thumbnail once; ``thumbnails`` updates when it arrives.
    func loadThumbnail(_ attachment: ChiefMobileAttachment) {
        guard attachment.hasThumbnail, thumbnails[attachment.id] == nil,
              !thumbnailRequests.contains(attachment.id), let source else { return }
        thumbnailRequests.insert(attachment.id)
        Task {
            if let data = try? await source.thumbnail(id: attachment.id), let image = UIImage(data: data) {
                thumbnails[attachment.id] = image
            } else {
                thumbnailRequests.remove(attachment.id)
            }
        }
    }

    private func upload(_ id: UUID, file: URL, name: String, removeAfter: Bool) async {
        defer { if removeAfter { try? FileManager.default.removeItem(at: file) } }
        guard let source else {
            fail(id, L10n.string("mobile.chief.notConnected.title", defaultValue: "Not Connected"))
            return
        }
        do {
            let attachment = try await source.upload(file: file, name: name) { fraction in
                Task { @MainActor [weak self] in self?.setProgress(id, fraction) }
            }
            update(id) { $0.state = .uploaded(attachment) }
        } catch MobileChiefUploadError.rejected(let reason?) {
            fail(id, reason)
        } catch {
            fail(id, L10n.string("mobile.chief.attachment.uploadFailed", defaultValue: "Upload failed."))
        }
    }

    private func setProgress(_ id: UUID, _ fraction: Double) {
        update(id) { pending in
            if case .uploading = pending.state { pending.state = .uploading(fraction) }
        }
    }

    private func fail(_ id: UUID, _ reason: String) {
        update(id) { $0.state = .failed(reason) }
    }

    private func update(_ id: UUID, _ change: (inout ChiefPendingAttachment) -> Void) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else { return }
        change(&pendingAttachments[index])
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }

    /// The photo scaled to `maxPixels` on its longest edge, as a JPEG in the temporary directory.
    private static func writeJPEG(_ image: UIImage, maxPixels: Int) -> URL? {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        let factor = min(1, CGFloat(maxPixels) / max(longest, 1))
        let size = CGSize(width: (image.size.width * image.scale * factor).rounded(),
                          height: (image.size.height * image.scale * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = scaled.jpegData(compressionQuality: 0.85) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chief-\(UUID().uuidString).jpg")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Sends a reply's choice-button option as the user's next message.
    func choose(_ option: String, entryID: String) async {
        chosenEntryIDs.insert(entryID)
        if !(await send(option, choiceEntryID: entryID)) {
            chosenEntryIDs.remove(entryID)
        }
    }

    /// Answers an approval card.
    func answer(entryID: String, choice: String) async {
        guard let source, !answeringEntryIDs.contains(entryID) else { return }
        actionError = nil
        answeringEntryIDs.insert(entryID)
        defer { answeringEntryIDs.remove(entryID) }
        do {
            try await source.answer(entryID: entryID, choice: choice)
        } catch {
            actionError = L10n.string(
                "mobile.chief.error.answer",
                defaultValue: "Couldn't answer. The request may have expired."
            )
            requestRefresh()
        }
    }

    /// Stops Chief's running turn.
    func stop() async {
        guard let source else { return }
        actionError = nil
        do {
            try await source.stop()
        } catch {
            actionError = L10n.string("mobile.chief.error.stop", defaultValue: "Couldn't stop Chief.")
        }
    }

    /// The choice buttons to show under the last reply, if any.
    var visibleChoices: (entryID: String, options: [String])? {
        guard let choices = transcript.activeChoices, !chosenEntryIDs.contains(choices.entryID) else { return nil }
        return choices
    }

    /// The chat as shown: Chief's rows, then messages still on their way.
    var rows: [ChiefMobileEntry] {
        outgoing.isEmpty ? transcript.entries : transcript.entries + outgoing.map(\.entry)
    }

    /// Drops sent messages whose row the Mac's chat now shows: a user row with
    /// the same text, dated from shortly before the send on (an older row with
    /// the same words is an earlier message).
    private func dropDeliveredMessages() {
        guard !outgoing.isEmpty else { return }
        var candidates = transcript.entries.suffix(40).filter { $0.knownKind == .user }
        outgoing.removeAll { message in
            let earliest = message.entry.date.addingTimeInterval(-30)
            guard let index = candidates.firstIndex(where: { $0.text == message.entry.text && $0.date >= earliest })
            else { return false }
            candidates.remove(at: index)
            return true
        }
    }

    private func requestRefresh() {
        if isRefreshing {
            refreshAgain = true
        } else {
            Task { await refresh() }
        }
    }
}
#endif
