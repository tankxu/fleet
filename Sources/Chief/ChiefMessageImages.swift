import AppKit
import CmuxChief
import ImageIO
import SwiftUI

// MARK: - Loading

/// What a chat thumbnail can show for a reference.
enum ChiefImageLoadResult {
    case image(NSImage, pixelSize: CGSize?)
    /// The file is not there (deleted temp file, typo).
    case missing
    /// Too big to decode for a preview; Open still works.
    case tooLarge
    /// Not an image, a network failure, or a decode failure.
    case unavailable
}

/// Loads downscaled images for the chat and the viewer off the main thread.
/// Successful decodes are cached by path, size and modification date (or URL),
/// so scrolling the chat does not decode again.
enum ChiefImageLoader {
    /// Files above this are not decoded for a thumbnail.
    static let maximumFileBytes: Int64 = 150 * 1024 * 1024
    /// Downloads above this are abandoned.
    static let maximumDownloadBytes = 25 * 1024 * 1024
    /// Images above this many pixels are not decoded.
    static let maximumPixelCount: Double = 400_000_000

    private final class Decoded {
        let image: NSImage
        let pixelSize: CGSize?
        init(image: NSImage, pixelSize: CGSize?) {
            self.image = image
            self.pixelSize = pixelSize
        }
    }

    private static let cache: NSCache<NSString, Decoded> = {
        let cache = NSCache<NSString, Decoded>()
        cache.totalCostLimit = 192 * 1024 * 1024
        return cache
    }()

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    /// A decode of `reference` whose longer side is at most `maxPixelSize`.
    static func load(_ reference: ChiefImageReference, maxPixelSize: Int) async -> ChiefImageLoadResult {
        switch reference {
        case .file(let path):
            return await Task.detached(priority: .userInitiated) {
                loadFile(path: path, maxPixelSize: maxPixelSize)
            }.value
        case .remote(let url):
            return await loadRemote(url: url, maxPixelSize: maxPixelSize)
        }
    }

    private static func loadFile(path: String, maxPixelSize: Int) -> ChiefImageLoadResult {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return .missing }
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else { return .unavailable }
        let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        if bytes > maximumFileBytes { return .tooLarge }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(bytes)|\(modified)|\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) { return .image(cached.image, pixelSize: cached.pixelSize) }

        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return .unavailable }
        let result = decode(source: source, maxPixelSize: maxPixelSize) ?? vectorFallback(url: url)
        store(result, key: key)
        return result
    }

    private static func loadRemote(url: URL, maxPixelSize: Int) async -> ChiefImageLoadResult {
        let key = "\(url.absoluteString)|\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) { return .image(cached.image, pixelSize: cached.pixelSize) }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return http.statusCode == 404 ? .missing : .unavailable
            }
            if response.expectedContentLength > Int64(maximumDownloadBytes) { return .tooLarge }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                data.append(byte)
                if data.count > maximumDownloadBytes { return .tooLarge }
            }
            let result = await Task.detached(priority: .userInitiated) { () -> ChiefImageLoadResult in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return .unavailable }
                return decode(source: source, maxPixelSize: maxPixelSize)
                    ?? NSImage(data: data).flatMap { $0.isValid ? .image($0, pixelSize: $0.size) : nil }
                    ?? .unavailable
            }.value
            store(result, key: key)
            return result
        } catch {
            return .unavailable
        }
    }

    /// ImageIO's downscaled decode, or nil when ImageIO can't read the source.
    private static func decode(source: CGImageSource, maxPixelSize: Int) -> ChiefImageLoadResult? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        var pixelSize: CGSize?
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
            pixelSize = CGSize(width: width.doubleValue, height: height.doubleValue)
            if width.doubleValue * height.doubleValue > maximumPixelCount { return .tooLarge }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return .image(NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)), pixelSize: pixelSize)
    }

    /// SVG and other formats ImageIO does not rasterize.
    private static func vectorFallback(url: URL) -> ChiefImageLoadResult {
        guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0 else { return .unavailable }
        return .image(image, pixelSize: image.size)
    }

    private static func store(_ result: ChiefImageLoadResult, key: NSString) {
        guard case .image(let image, let pixelSize) = result else { return }
        let cost = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh * 4 } ?? 0
        cache.setObject(Decoded(image: image, pixelSize: pixelSize), forKey: key, cost: max(cost, 1))
    }
}

// MARK: - File actions

/// What a thumbnail's menu and the viewer can do with a reference.
@MainActor
enum ChiefImageActions {
    static func open(_ reference: ChiefImageReference) {
        switch reference {
        case .file(let path): NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .remote(let url): NSWorkspace.shared.open(url)
        }
    }

    static func revealInFinder(_ reference: ChiefImageReference) {
        guard case .file(let path) = reference else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copyLocation(_ reference: ChiefImageReference) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reference.displayString, forType: .string)
    }

    static func copyImage(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    static func fileExists(_ reference: ChiefImageReference) -> Bool {
        guard case .file(let path) = reference else { return true }
        return FileManager.default.fileExists(atPath: path)
    }
}

// MARK: - Inline thumbnails

/// The images a message mentions, under its text: one image shows large, more
/// form a grid. Values only (no store reference): rows sit below the transcript's
/// LazyVStack.
struct ChiefMessageImages: View {
    let references: [ChiefImageReference]

    /// Tiles shown before the rest fold into a "+N" tile.
    static let maximumTiles = 9

    var body: some View {
        if references.count == 1, let reference = references.first {
            ChiefImageTile(reference: reference, index: 0, all: references, style: .single, hiddenCount: 0)
        } else {
            let shown = Array(references.prefix(Self.maximumTiles))
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 6, alignment: .leading)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, reference in
                    ChiefImageTile(
                        reference: reference,
                        index: index,
                        all: references,
                        style: .grid,
                        hiddenCount: index == shown.count - 1 ? references.count - shown.count : 0
                    )
                }
            }
        }
    }
}

private struct ChiefImageTile: View {
    enum Style { case single, grid }

    let reference: ChiefImageReference
    let index: Int
    let all: [ChiefImageReference]
    let style: Style
    /// References past the last shown tile, drawn as "+N" over it.
    let hiddenCount: Int

    @State private var result: ChiefImageLoadResult?

    private static let singleMaxSize = CGSize(width: 260, height: 190)

    var body: some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .overlay {
                if hiddenCount > 0 {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.45))
                        Text(verbatim: "+\(hiddenCount)")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { ChiefImageViewerController.shared.show(all, index: index) }
            .help(reference.displayString)
            .contextMenu { menu }
            .task(id: reference) {
                result = await ChiefImageLoader.load(reference, maxPixelSize: style == .single ? 640 : 320)
            }
            .accessibilityElement()
            .accessibilityLabel(reference.fileName)
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case .image(let image, _):
            switch style {
            case .single:
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(Self.singleMaxSize.width, image.size.width),
                           maxHeight: min(Self.singleMaxSize.height, image.size.height))
            case .grid:
                Color.primary.opacity(0.05)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    )
                    .clipped()
            }
        case .none:
            placeholder {
                ProgressView().controlSize(.small)
            }
        case .missing:
            placeholder {
                notice(symbol: "photo.badge.exclamationmark",
                       text: String(localized: "chief.image.missing", defaultValue: "File not found"))
            }
        case .tooLarge:
            placeholder {
                notice(symbol: "photo",
                       text: String(localized: "chief.image.tooLarge", defaultValue: "Too large to preview"))
            }
        case .unavailable:
            placeholder {
                notice(symbol: "photo.badge.exclamationmark",
                       text: String(localized: "chief.image.unavailable", defaultValue: "Can't show image"))
            }
        }
    }

    private func placeholder(@ViewBuilder _ inner: () -> some View) -> some View {
        Color.primary.opacity(0.05)
            .frame(width: style == .single ? 200 : nil, height: style == .single ? 110 : nil)
            .aspectRatio(style == .grid ? 1 : nil, contentMode: .fit)
            .overlay(inner().padding(6))
    }

    private func notice(symbol: String, text: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
            Text(text)
                .font(ChiefType.meta)
                .foregroundStyle(.secondary)
            Text(reference.fileName)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private var menu: some View {
        Button(String(localized: "chief.image.open", defaultValue: "Open")) { ChiefImageActions.open(reference) }
        if case .file = reference {
            Button(String(localized: "chief.image.showInFinder", defaultValue: "Show in Finder")) {
                ChiefImageActions.revealInFinder(reference)
            }
        }
        if case .image(let image, _) = result {
            Button(String(localized: "chief.image.copyImage", defaultValue: "Copy Image")) { ChiefImageActions.copyImage(image) }
        }
        Button(String(localized: "chief.image.copyLocation", defaultValue: "Copy Path")) {
            ChiefImageActions.copyLocation(reference)
        }
    }
}

// MARK: - Viewer

/// The large-image window a thumbnail click opens: one image fitted to most of
/// the screen, with the message's other images a click or arrow key away.
@MainActor
final class ChiefImageViewerController: NSObject, NSWindowDelegate {
    static let shared = ChiefImageViewerController()

    private var panel: ChiefImageViewerPanel?
    private let model = ChiefImageViewerModel()

    func show(_ references: [ChiefImageReference], index: Int) {
        guard references.indices.contains(index) else { return }
        model.references = references
        model.index = index
        let panel = panel ?? makePanel()
        if !panel.isVisible {
            panel.setFrame(Self.initialFrame(), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> ChiefImageViewerPanel {
        let panel = ChiefImageViewerPanel(
            contentRect: Self.initialFrame(),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        // Above Chief's panel, which opened it, pinned or not.
        panel.level = NSWindow.Level(rawValue: ChiefPanelController.pinnedLevel.rawValue + 1)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = NSSize(width: 360, height: 280)
        panel.delegate = self
        panel.onKey = { [weak self] key in self?.handle(key) ?? false }
        panel.contentView = NSHostingView(rootView: ChiefImageViewerView(model: model))
        self.panel = panel
        return panel
    }

    private func handle(_ key: ChiefImageViewerPanel.Key) -> Bool {
        switch key {
        case .escape: close()
        case .previous: model.step(-1)
        case .next: model.step(1)
        }
        return true
    }

    private static func initialFrame() -> NSRect {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: (visible.width * 0.72).rounded(), height: (visible.height * 0.8).rounded())
        return NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
    }
}

final class ChiefImageViewerPanel: NSPanel {
    enum Key { case escape, previous, next }

    var onKey: ((Key) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        let key: Key?
        switch event.keyCode {
        case 53: key = .escape
        case 123: key = .previous
        case 124: key = .next
        default: key = nil
        }
        if let key, onKey?(key) == true { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        _ = onKey?(.escape)
    }
}

@MainActor
final class ChiefImageViewerModel: ObservableObject {
    @Published var references: [ChiefImageReference] = []
    @Published var index = 0

    var current: ChiefImageReference? { references.indices.contains(index) ? references[index] : nil }

    func step(_ delta: Int) {
        guard !references.isEmpty else { return }
        index = (index + delta + references.count) % references.count
    }
}

private struct ChiefImageViewerView: View {
    @ObservedObject var model: ChiefImageViewerModel

    @State private var result: ChiefImageLoadResult?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                stage
                if model.references.count > 1 {
                    HStack {
                        arrow("chevron.left") { model.step(-1) }
                        Spacer()
                        arrow("chevron.right") { model.step(1) }
                    }
                    .padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: model.current) {
            result = nil
            guard let current = model.current else { return }
            let screen = NSScreen.main
            let longest = max(screen?.frame.width ?? 1920, screen?.frame.height ?? 1080) * (screen?.backingScaleFactor ?? 2)
            result = await ChiefImageLoader.load(current, maxPixelSize: Int(min(longest, 6144)))
        }
    }

    @ViewBuilder
    private var stage: some View {
        switch result {
        case .image(let image, _):
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                .padding(EdgeInsets(top: 34, leading: 20, bottom: 16, trailing: 20))
                .contextMenu {
                    Button(String(localized: "chief.image.copyImage", defaultValue: "Copy Image")) { ChiefImageActions.copyImage(image) }
                }
        case .none:
            ProgressView()
        case .missing:
            notice(String(localized: "chief.image.missing", defaultValue: "File not found"))
        case .tooLarge:
            notice(String(localized: "chief.image.tooLargeViewer", defaultValue: "This image is too large to preview here. Open it in another app instead."))
        case .unavailable:
            notice(String(localized: "chief.image.unavailable", defaultValue: "Can't show image"))
        }
    }

    private func notice(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.current?.fileName ?? "")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detailText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(model.current?.displayString ?? "")
            Spacer(minLength: 8)
            if let current = model.current {
                Button(String(localized: "chief.image.open", defaultValue: "Open")) { ChiefImageActions.open(current) }
                    .disabled(!ChiefImageActions.fileExists(current))
                if case .file = current {
                    Button(String(localized: "chief.image.showInFinder", defaultValue: "Show in Finder")) {
                        ChiefImageActions.revealInFinder(current)
                    }
                    .disabled(!ChiefImageActions.fileExists(current))
                }
                Button(String(localized: "chief.image.copyLocation", defaultValue: "Copy Path")) {
                    ChiefImageActions.copyLocation(current)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var detailText: String {
        var parts: [String] = []
        if model.references.count > 1 {
            parts.append(String(
                format: String(localized: "chief.image.position", defaultValue: "%1$d of %2$d"),
                model.index + 1,
                model.references.count
            ))
        }
        if case .image(_, let pixelSize?) = result, pixelSize.width > 0 {
            parts.append(String(
                format: String(localized: "chief.image.dimensions", defaultValue: "%1$d × %2$d"),
                Int(pixelSize.width.rounded()),
                Int(pixelSize.height.rounded())
            ))
        }
        parts.append(model.current?.displayString ?? "")
        return parts.joined(separator: " · ")
    }

    private func arrow(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }
}
