#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
import SwiftUI
import UIKit

/// The files waiting to go with the next message, above the text field.
struct ChiefComposerAttachmentTray: View {
    let attachments: [ChiefPendingAttachment]
    let remove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    ChiefComposerAttachmentChip(attachment: attachment) { remove(attachment.id) }
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityIdentifier("ChiefAttachmentTray")
    }
}

private struct ChiefComposerAttachmentChip: View {
    let attachment: ChiefPendingAttachment
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            preview
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if case .uploading(let fraction) = attachment.state {
                        ProgressView(value: fraction)
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .padding(6)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case .failed(let reason) = attachment.state {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else if let uploaded = attachment.uploaded {
                    Text(ByteCountFormatter.string(fromByteCount: uploaded.size, countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 140, alignment: .leading)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("mobile.chief.attachment.remove", defaultValue: "Remove"))
        }
        .padding(6)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var preview: some View {
        if let image = attachment.preview {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: "doc")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .tertiarySystemBackground))
        }
    }
}

/// A sent message's attachments: image thumbnails from the Mac, and file rows.
struct ChiefSentAttachmentsView: View {
    let attachments: [ChiefMobileAttachment]
    /// Thumbnails already fetched, by attachment id.
    let thumbnails: [String: UIImage]
    /// Asks for an image's thumbnail (fetched once).
    let loadThumbnail: (ChiefMobileAttachment) -> Void

    var body: some View {
        let images = attachments.filter(\.isImage)
        let files = attachments.filter { !$0.isImage }
        VStack(alignment: .trailing, spacing: 6) {
            if !images.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 120), spacing: 6)],
                          alignment: .trailing, spacing: 6) {
                    ForEach(images) { image in
                        thumbnail(image)
                    }
                }
                .frame(maxWidth: images.count == 1 ? 200 : 260)
            }
            ForEach(files) { file in
                HStack(spacing: 6) {
                    Image(systemName: "doc.fill").foregroundStyle(.secondary)
                    Text(file.name)
                        .font(.footnote)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func thumbnail(_ attachment: ChiefMobileAttachment) -> some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            if let image = thumbnails[attachment.id] {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onAppear { loadThumbnail(attachment) }
        .accessibilityLabel(attachment.name)
    }
}

/// The system camera, returning the photo taken.
struct ChiefCameraPicker: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ChiefCameraPicker

        init(_ parent: ChiefCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onPhoto(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif
