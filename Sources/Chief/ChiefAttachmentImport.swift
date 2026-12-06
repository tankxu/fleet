import AppKit
import CmuxChief
import UniformTypeIdentifiers

/// Something the user offered as an attachment: a file, or image bytes with no file behind them.
enum ChiefAttachmentSource: Sendable {
    case file(URL)
    case data(Data, name: String)
}

/// Turns pasteboards and drops into ``ChiefAttachmentSource``s, and imports them off the main thread.
enum ChiefAttachmentImport {
    /// Files copied in Finder, or a copied image (a screenshot) when there is no text to paste.
    /// Empty when the pasteboard holds only text, so a normal paste goes ahead.
    static func sources(from pasteboard: NSPasteboard) -> [ChiefAttachmentSource] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls.map { .file($0) }
        }
        guard pasteboard.string(forType: .string) == nil,
              let png = pngData(from: pasteboard) else { return [] }
        return [.data(png, name: screenshotName())]
    }

    /// The files and images in a drop.
    static func sources(from providers: [NSItemProvider]) async -> [ChiefAttachmentSource] {
        var sources: [ChiefAttachmentSource] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let url = await loadFileURL(provider) {
                sources.append(.file(url))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = await loadData(provider, type: UTType.image.identifier) {
                let image = NSImage(data: data)
                let png = image.flatMap(pngData(from:)) ?? data
                let base = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? "Image"
                sources.append(.data(png, name: base + ".png"))
            }
        }
        return sources
    }

    /// Copies the sources into Chief's attachments directory, off the main thread.
    ///
    /// - Returns: The stored attachments, and a message for each one that failed.
    static func importSources(_ sources: [ChiefAttachmentSource],
                              into store: ChiefAttachmentStore) async -> ([ChiefAttachment], [String]) {
        await Task.detached(priority: .userInitiated) {
            var made: [ChiefAttachment] = []
            var errors: [String] = []
            for source in sources {
                do {
                    switch source {
                    case .file(let url):
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        made.append(try store.importFile(at: url))
                    case let .data(data, name):
                        made.append(try store.importData(data, name: name))
                    }
                } catch {
                    errors.append(String(describing: error))
                }
            }
            return (made, errors)
        }.value
    }

    private static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return pngData(from: image)
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func screenshotName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Screenshot \(formatter.string(from: Date())).png"
    }

    private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL).map { $0 as URL })
            }
        }
    }

    private static func loadData(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
