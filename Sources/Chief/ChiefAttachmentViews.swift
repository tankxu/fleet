import AppKit
import CmuxChief
import SwiftUI
import UniformTypeIdentifiers

/// The files waiting to go with the next message, above the text box.
struct ChiefAttachmentTray: View {
    let attachments: [ChiefAttachment]
    let isImporting: Bool
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    ChiefAttachmentChip(attachment: attachment) { remove(attachment.id) }
                }
                if isImporting {
                    ProgressView().controlSize(.small).padding(.horizontal, 6)
                }
            }
        }
    }
}

/// One pending attachment: a thumbnail or the file's icon, its name, and a remove button.
private struct ChiefAttachmentChip: View {
    let attachment: ChiefAttachment
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ChiefAttachmentIcon(attachment: attachment, side: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(attachment.name)
                    .font(ChiefType.meta)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ChiefAttachmentText.byteCount(attachment.size))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 120, alignment: .leading)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chief.attachment.remove", defaultValue: "Remove"))
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A sent message's attachments: images as the chat's thumbnail grid, other files as rows that reveal the file.
struct ChiefSentAttachments: View {
    let attachments: [ChiefAttachment]

    var body: some View {
        let images = attachments.filter { $0.kind == .image }
        let files = attachments.filter { $0.kind != .image }
        VStack(alignment: .trailing, spacing: 6) {
            if !images.isEmpty {
                ChiefMessageImages(references: images.map { .file($0.path) })
            }
            ForEach(files) { file in
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                } label: {
                    HStack(spacing: 6) {
                        ChiefAttachmentIcon(attachment: file, side: 22)
                        Text(file.name)
                            .font(ChiefType.meta)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(ChiefAttachmentText.byteCount(file.size))
                            .font(ChiefType.meta)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(String(localized: "chief.attachment.reveal", defaultValue: "Show in Finder"))
            }
        }
    }
}

/// An attachment's thumbnail, or the Finder icon of a file (or of a deleted one's type).
private struct ChiefAttachmentIcon: View {
    let attachment: ChiefAttachment
    let side: CGFloat

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .aspectRatio(contentMode: attachment.kind == .image ? .fill : .fit)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var icon: NSImage {
        if attachment.kind == .image,
           let image = NSImage(contentsOfFile: attachment.thumbnailPath ?? attachment.path) {
            return image
        }
        if FileManager.default.fileExists(atPath: attachment.path) {
            return NSWorkspace.shared.icon(forFile: attachment.path)
        }
        let ext = (attachment.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }
}
