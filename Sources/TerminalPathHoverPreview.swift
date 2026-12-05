import AppKit
import CmuxTerminalCore
import ImageIO

/// Cell geometry of a terminal view in the view's own (y-up) coordinates.
struct TerminalPathHoverGrid: Equatable {
    let columns: Int
    let rows: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let paddingLeft: CGFloat
    let paddingTop: CGFloat
    let viewHeight: CGFloat

    func cell(at point: NSPoint) -> TerminalPathHoverCell? {
        guard cellWidth > 0, cellHeight > 0, columns > 0, rows > 0 else { return nil }
        let x = point.x - paddingLeft
        let yFromTop = viewHeight - point.y - paddingTop
        guard x >= 0, yFromTop >= 0 else { return nil }
        let column = Int(x / cellWidth)
        let row = Int(yFromTop / cellHeight)
        guard column < columns, row < rows else { return nil }
        return TerminalPathHoverCell(row: row, column: column)
    }

    /// Rect of `columns` on viewport `row`, in view coordinates.
    func rect(row: Int, startColumn: Int, endColumn: Int) -> NSRect {
        let top = paddingTop + CGFloat(row) * cellHeight
        return NSRect(
            x: paddingLeft + CGFloat(startColumn) * cellWidth,
            y: viewHeight - top - cellHeight,
            width: CGFloat(max(endColumn - startColumn, 1)) * cellWidth,
            height: cellHeight
        )
    }
}

struct TerminalPathHoverCell: Equatable {
    let row: Int
    let column: Int
}

/// Where a hover lookup may resolve paths. `nil` from the host means the
/// terminal's files are not on this Mac (remote/SSH), so nothing is resolved.
struct TerminalPathHoverContext {
    let workingDirectory: String?
}

/// The terminal view side of path hover: geometry, row text, and opening.
@MainActor
protocol TerminalPathHoverPreviewHost: AnyObject {
    var pathHoverHostView: NSView { get }
    func pathHoverGrid() -> TerminalPathHoverGrid?
    func pathHoverReadViewportRow(_ row: Int, columns: Int) -> String?
    func pathHoverContext() -> TerminalPathHoverContext?
    /// Opens `path` through the same routing a terminal link click uses.
    func pathHoverOpenThroughLinkRouting(_ path: String)
}

/// Shows a thumbnail popover when the pointer rests on an image path, draws an
/// underline across every row of a wrapped path, and lets Cmd-click open a
/// path that Ghostty's per-row link matcher only partially recognizes.
///
/// Typing cost is one `isActive` check in `keyDown`. Pointer moves only
/// compare the hovered cell and restart a short timer; row text is read after
/// the pointer rests, and file-system probing plus thumbnail decoding run off
/// the main thread.
@MainActor
final class TerminalPathHoverPreviewController {
    static let resolveDelay: Duration = .milliseconds(350)
    static let dismissGrace: Duration = .milliseconds(300)

    private weak var host: (any TerminalPathHoverPreviewHost)?
    private let underlineView = TerminalPathHoverUnderlineView(frame: .zero)
    private var popover: NSPopover?
    private var popoverPointerInside = false
    private var hoverTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var generation = 0
    private var hoveredCell: TerminalPathHoverCell?
    private var commandHeld = false
    private var active: ActiveMatch?

    private struct ActiveMatch {
        let match: TerminalWrappedPathMatch
        /// Viewport row of `rows[0]` handed to the finder.
        let firstRow: Int
        let grid: TerminalPathHoverGrid
        let isImage: Bool

        func contains(_ cell: TerminalPathHoverCell) -> Bool {
            match.contains(row: cell.row - firstRow, column: cell.column)
        }
    }

    init(host: any TerminalPathHoverPreviewHost) {
        self.host = host
        underlineView.isHidden = true
        host.pathHoverHostView.addSubview(underlineView, positioned: .above, relativeTo: nil)
    }

    /// True while a lookup is pending or anything is on screen.
    var isActive: Bool { hoverTask != nil || active != nil || popover != nil }

#if DEBUG
    var debugSnapshot: [String: Any] {
        [
            "created": true,
            "pending": hoverTask != nil,
            "hovered": hoveredCell.map { "\($0.row):\($0.column)" } ?? NSNull(),
            "path": active?.match.path ?? NSNull(),
            "wrapped": active?.match.isWrapped ?? false,
            "image": active?.isImage ?? false,
            "popover": popover?.isShown ?? false,
        ]
    }
#endif

    // MARK: - Pointer input

    func pointerMoved(to point: NSPoint, modifierFlags: NSEvent.ModifierFlags) {
        commandHeld = Self.isCommandOnly(modifierFlags)
        guard let host, let grid = host.pathHoverGrid(), let cell = grid.cell(at: point) else {
            hoveredCell = nil
            leaveActiveMatch()
            return
        }
        if let active, active.grid == grid, active.contains(cell) {
            hoveredCell = cell
            dismissTask?.cancel()
            dismissTask = nil
            refreshUnderline()
            return
        }
        leaveActiveMatch()
        guard cell != hoveredCell else { return }
        hoveredCell = cell
        scheduleLookup()
    }

    func modifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        let held = Self.isCommandOnly(flags)
        guard held != commandHeld else { return }
        commandHeld = held
        refreshUnderline()
    }

    func pointerExited() {
        hoveredCell = nil
        hoverTask?.cancel()
        hoverTask = nil
        guard active != nil else { return }
        if popover != nil {
            scheduleDismiss()
        } else {
            dismiss()
        }
    }

    /// Hides everything and cancels pending work. Called for typing, scroll,
    /// clicks, and view teardown.
    func dismiss() {
        generation &+= 1
        hoverTask?.cancel()
        hoverTask = nil
        hidePresentation()
    }

    /// Takes the underline and popover down but keeps a pending lookup: the
    /// pointer may already rest on the next path of a list, and that lookup is
    /// what shows its preview.
    private func hidePresentation() {
        dismissTask?.cancel()
        dismissTask = nil
        active = nil
        underlineView.update(rects: [])
        popoverPointerInside = false
        if let popover {
            self.popover = nil
            popover.close()
        }
    }

    /// The path a Cmd-click at `point` should open instead of Ghostty's own
    /// link, or nil to let Ghostty handle the click. Only wrapped paths are
    /// claimed: single-row paths already match in Ghostty.
    func commandClickPath(at point: NSPoint, modifierFlags: NSEvent.ModifierFlags) -> String? {
        guard Self.isCommandOnly(modifierFlags),
              let host,
              let grid = host.pathHoverGrid(),
              let cell = grid.cell(at: point) else { return nil }
        if let active, active.grid == grid, active.contains(cell) {
            return active.match.isWrapped ? active.match.path : nil
        }
        // A quick click can land before the hover lookup finished. A Cmd-click
        // is a deliberate action, so resolve synchronously like the existing
        // Cmd-click word fallback does.
        guard let request = lookupRequest(host: host, grid: grid, cell: cell),
              let match = request.resolve(),
              match.isWrapped else { return nil }
        return match.path
    }

    // MARK: - Lookup

    private struct LookupRequest: Sendable {
        let rows: [String]
        let firstRow: Int
        let cell: TerminalPathHoverCell
        let workingDirectory: String?

        func resolve() -> TerminalWrappedPathMatch? {
            TerminalWrappedPathFinder().findPath(
                rows: rows,
                row: cell.row - firstRow,
                column: cell.column,
                cwd: workingDirectory
            )
        }
    }

    private func lookupRequest(
        host: any TerminalPathHoverPreviewHost,
        grid: TerminalPathHoverGrid,
        cell: TerminalPathHoverCell
    ) -> LookupRequest? {
        guard let context = host.pathHoverContext() else { return nil }
        let reach = 8
        let firstRow = max(0, cell.row - reach)
        let lastRow = min(grid.rows - 1, cell.row + reach)
        guard firstRow <= lastRow else { return nil }
        var rows: [String] = []
        rows.reserveCapacity(lastRow - firstRow + 1)
        for row in firstRow...lastRow {
            rows.append(host.pathHoverReadViewportRow(row, columns: grid.columns) ?? "")
        }
        return LookupRequest(
            rows: rows,
            firstRow: firstRow,
            cell: cell,
            workingDirectory: context.workingDirectory
        )
    }

    private func scheduleLookup() {
        hoverTask?.cancel()
        generation &+= 1
        let token = generation
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.resolveDelay)
            guard !Task.isCancelled else { return }
            await self?.performLookup(token: token)
        }
    }

    private func performLookup(token: Int) async {
        defer { if token == generation { hoverTask = nil } }
        guard token == generation,
              NSEvent.pressedMouseButtons == 0,
              let host,
              let cell = hoveredCell,
              let grid = host.pathHoverGrid(),
              let request = lookupRequest(host: host, grid: grid, cell: cell) else { return }

        let resolved = await Task.detached(priority: .userInitiated) { () -> (TerminalWrappedPathMatch, TerminalImagePreviewInfo?)? in
            guard let match = request.resolve() else { return nil }
            guard TerminalImagePathClassifier.isPreviewableImagePath(match.path) else {
                return (match, nil)
            }
            return (match, TerminalImagePreviewInfo.load(path: match.path))
        }.value

        guard token == generation, !Task.isCancelled, let resolved else { return }
        let (match, info) = resolved
        let candidate = ActiveMatch(match: match, firstRow: request.firstRow, grid: grid, isImage: info != nil)
        // Only wrapped paths and previewable images get UI of their own;
        // everything else keeps Ghostty's built-in link behavior.
        guard candidate.isImage || match.isWrapped,
              let current = hoveredCell, candidate.contains(current) else { return }
        // The previous path's popover may still be in its grace period.
        hidePresentation()
        active = candidate
        refreshUnderline()
        if let info { showPopover(info: info, active: candidate) }
    }

    // MARK: - Presentation

    private func refreshUnderline() {
        guard let active, let host else {
            underlineView.update(rects: [])
            return
        }
        // Wrapped non-image paths only underline while Cmd is held, matching
        // Ghostty's own link affordance. Images always underline while hovered
        // so the preview has a visible owner.
        guard active.isImage || commandHeld else {
            underlineView.update(rects: [])
            return
        }
        let hostView = host.pathHoverHostView
        if underlineView.superview !== hostView {
            hostView.addSubview(underlineView, positioned: .above, relativeTo: nil)
        }
        underlineView.frame = hostView.bounds
        underlineView.update(rects: active.match.spans.map {
            active.grid.rect(row: $0.row + active.firstRow, startColumn: $0.startColumn, endColumn: $0.endColumn)
        })
    }

    private func showPopover(info: TerminalImagePreviewInfo, active: ActiveMatch) {
        guard let host, let window = host.pathHoverHostView.window, window.isVisible else { return }
        let hostView = host.pathHoverHostView
        let anchorSpan = active.match.spans.first { span in
            hoveredCell.map { span.contains(row: $0.row - active.firstRow, column: $0.column) } ?? false
        } ?? active.match.spans[0]
        // On the hovered row, but as wide as the whole path, so a popover beside
        // it never covers a longer row of the same wrapped path.
        let spanRect = active.grid.rect(
            row: anchorSpan.row + active.firstRow,
            startColumn: active.match.spans.map(\.startColumn).min() ?? anchorSpan.startColumn,
            endColumn: active.match.spans.map(\.endColumn).max() ?? anchorSpan.endColumn
        ).intersection(hostView.bounds)
        guard !spanRect.isNull, !spanRect.isEmpty else { return }

        let content = TerminalImagePreviewPopoverViewController(
            info: info,
            actions: TerminalImagePreviewPopoverActions(
                open: { [weak self] in self?.perform { TerminalImagePreviewFileActions.openWithDefaultApp(path: info.path) } },
                revealInFinder: { [weak self] in self?.perform { TerminalImagePreviewFileActions.revealInFinder(path: info.path) } },
                copyImage: { [weak self] in self?.perform { TerminalImagePreviewFileActions.copyImage(path: info.path) } },
                copyPath: { [weak self] in self?.perform { TerminalImagePreviewFileActions.copyPath(info.path) } },
                pointerInsideChanged: { [weak self] inside in self?.popoverPointerInsideChanged(inside) }
            )
        )
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = content
        self.popover?.close()
        self.popover = popover
        let placement = Self.popoverPlacement(for: spanRect, in: hostView, contentSize: content.view.fittingSize)
        popover.show(relativeTo: placement.anchor, of: hostView, preferredEdge: placement.edge)
    }

    /// Beside the path when the screen has room, else above it. A popover
    /// above or below would cover the neighbouring rows, which is where the
    /// next path of a list sits, and keep the pointer from reaching it.
    private static func popoverPlacement(
        for span: NSRect,
        in view: NSView,
        contentSize: NSSize
    ) -> (anchor: NSRect, edge: NSRectEdge) {
        guard let window = view.window, let screen = window.screen ?? NSScreen.main else { return (span, .maxY) }
        let onScreen = window.convertToScreen(view.convert(span, to: nil))
        let visible = screen.visibleFrame
        // Popover chrome and arrow add a little to the content width.
        let needed = contentSize.width + 24
        if visible.maxX - onScreen.maxX >= needed {
            return (NSRect(x: span.maxX, y: span.minY, width: 1, height: span.height), .maxX)
        }
        if onScreen.minX - visible.minX >= needed {
            return (NSRect(x: span.minX - 1, y: span.minY, width: 1, height: span.height), .minX)
        }
        return (span, .maxY)
    }

    private func perform(_ action: () -> Void) {
        action()
        dismiss()
    }

    private func popoverPointerInsideChanged(_ inside: Bool) {
        popoverPointerInside = inside
        if inside {
            dismissTask?.cancel()
            dismissTask = nil
        } else if hoveredCell.flatMap({ cell in active.map { $0.contains(cell) } }) != true {
            scheduleDismiss()
        }
    }

    private func leaveActiveMatch() {
        guard active != nil else { return }
        if popover != nil {
            scheduleDismiss()
        } else {
            hidePresentation()
        }
    }

    private func scheduleDismiss() {
        guard dismissTask == nil else { return }
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.dismissGrace)
            guard !Task.isCancelled, let self else { return }
            self.dismissTask = nil
            if self.popoverPointerInside { return }
            if let cell = self.hoveredCell, let active = self.active, active.contains(cell) { return }
            self.hidePresentation()
        }
    }

    private static func isCommandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
    }
}

// MARK: - Underline

final class TerminalPathHoverUnderlineView: NSView {
    private var rects: [NSRect] = []

    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(rects: [NSRect]) {
        guard rects != self.rects else { return }
        self.rects = rects
        isHidden = rects.isEmpty
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rects.isEmpty else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.9).setFill()
        let thickness: CGFloat = 1
        for rect in rects {
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: thickness).fill()
        }
    }
}

// MARK: - Preview data

/// Everything the popover shows, loaded off the main thread.
final class TerminalImagePreviewInfo: @unchecked Sendable {
    let path: String
    let thumbnail: NSImage
    let pixelSize: CGSize?
    let byteCount: Int64?
    let defaultAppName: String?

    private init(path: String, thumbnail: NSImage, pixelSize: CGSize?, byteCount: Int64?, defaultAppName: String?) {
        self.path = path
        self.thumbnail = thumbnail
        self.pixelSize = pixelSize
        self.byteCount = byteCount
        self.defaultAppName = defaultAppName
    }

    static let maximumThumbnailPixelSize = 640

    /// Loads a downscaled thumbnail and metadata. Returns nil when the path is
    /// not a regular file or cannot be decoded as an image.
    static func load(path: String) -> TerminalImagePreviewInfo? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) == .typeRegular else { return nil }
        let url = URL(fileURLWithPath: path)
        let byteCount = (attributes[.size] as? NSNumber)?.int64Value

        var thumbnail: NSImage?
        var pixelSize: CGSize?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 {
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                pixelSize = CGSize(width: width.doubleValue, height: height.doubleValue)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumThumbnailPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                thumbnail = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        if thumbnail == nil, let image = NSImage(contentsOf: url), image.isValid {
            // Vector formats (SVG, PDF) that ImageIO does not rasterize.
            thumbnail = image
            if pixelSize == nil, image.size.width > 0 { pixelSize = image.size }
        }
        guard let thumbnail else { return nil }

        var defaultAppName: String?
        if let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
            defaultAppName = FileManager.default.displayName(atPath: appURL.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        return TerminalImagePreviewInfo(
            path: path,
            thumbnail: thumbnail,
            pixelSize: pixelSize,
            byteCount: byteCount,
            defaultAppName: defaultAppName
        )
    }
}

// MARK: - File actions

/// The popover's file actions, kept free of popover state so other entry
/// points (menus, commands) can reuse them.
@MainActor
enum TerminalImagePreviewFileActions {
    static func openWithDefaultApp(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    static func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copyPath(_ path: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
    }

    /// Puts the image itself on the pasteboard: the original bytes for PNG,
    /// JPEG, and PDF, plus a TIFF rendition every image consumer accepts.
    @discardableResult
    static func copyImage(path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let image = NSImage(contentsOf: url), image.isValid else { return false }
        let item = NSPasteboardItem()
        let ext = url.pathExtension.lowercased()
        if let data = try? Data(contentsOf: url) {
            switch ext {
            case "png": item.setData(data, forType: .png)
            case "jpg", "jpeg": item.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg"))
            case "pdf": item.setData(data, forType: .pdf)
            default: break
            }
        }
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        guard !item.types.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}

// MARK: - Popover content

struct TerminalImagePreviewPopoverActions {
    let open: () -> Void
    let revealInFinder: () -> Void
    let copyImage: () -> Void
    let copyPath: () -> Void
    let pointerInsideChanged: (Bool) -> Void
}

final class TerminalImagePreviewPopoverViewController: NSViewController {
    private let info: TerminalImagePreviewInfo
    private let actions: TerminalImagePreviewPopoverActions

    static let maximumThumbnailSize = NSSize(width: 320, height: 220)

    init(info: TerminalImagePreviewInfo, actions: TerminalImagePreviewPopoverActions) {
        self.info = info
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override func loadView() {
        let root = TerminalImagePreviewPopoverRootView(onPointerInsideChanged: actions.pointerInsideChanged)

        let imageView = NSImageView(image: info.thumbnail)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        let fitted = Self.fittedSize(for: info.thumbnail.size)
        imageView.widthAnchor.constraint(equalToConstant: fitted.width).isActive = true
        imageView.heightAnchor.constraint(equalToConstant: fitted.height).isActive = true
        imageView.setAccessibilityLabel(String(
            localized: "terminal.imagePreview.thumbnail.accessibility",
            defaultValue: "Image preview"
        ))

        let nameLabel = NSTextField(labelWithString: (info.path as NSString).lastPathComponent)
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.toolTip = info.path

        let detailLabel = NSTextField(labelWithString: Self.detailText(for: info))
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail

        let openTitle: String
        if let appName = info.defaultAppName, !appName.isEmpty {
            openTitle = String(
                format: String(localized: "terminal.imagePreview.openInApp", defaultValue: "Open in %@"),
                appName
            )
        } else {
            openTitle = String(localized: "terminal.imagePreview.open", defaultValue: "Open")
        }
        let buttons = NSStackView(views: [
            Self.button(openTitle, action: #selector(openFile)),
            Self.button(String(localized: "terminal.imagePreview.showInFinder", defaultValue: "Show in Finder"), action: #selector(revealInFinder)),
            Self.button(String(localized: "terminal.imagePreview.copyImage", defaultValue: "Copy Image"), action: #selector(copyImage)),
            Self.button(String(localized: "terminal.imagePreview.copyPath", defaultValue: "Copy Path"), action: #selector(copyPath)),
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        for case let button as NSButton in buttons.arrangedSubviews { button.target = self }

        let stack = NSStackView(views: [imageView, nameLabel, detailLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: imageView)
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    static func fittedSize(for size: NSSize) -> NSSize {
        guard size.width > 0, size.height > 0 else { return maximumThumbnailSize }
        let scale = min(1, maximumThumbnailSize.width / size.width, maximumThumbnailSize.height / size.height)
        return NSSize(width: max(32, (size.width * scale).rounded()), height: max(32, (size.height * scale).rounded()))
    }

    static func detailText(for info: TerminalImagePreviewInfo) -> String {
        var parts: [String] = []
        if let size = info.pixelSize, size.width > 0, size.height > 0 {
            parts.append(String(
                format: String(localized: "terminal.imagePreview.dimensions", defaultValue: "%1$d × %2$d"),
                Int(size.width.rounded()),
                Int(size.height.rounded())
            ))
        }
        if let bytes = info.byteCount {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private static func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: nil, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // Keep keyboard focus in the terminal: the popover never takes focus
        // from a click on its buttons.
        button.refusesFirstResponder = true
        return button
    }

    @objc private func openFile() { actions.open() }
    @objc private func revealInFinder() { actions.revealInFinder() }
    @objc private func copyImage() { actions.copyImage() }
    @objc private func copyPath() { actions.copyPath() }
}

/// Reports pointer enter/exit so the hover controller can keep the popover
/// open while the pointer travels from the path into it.
private final class TerminalImagePreviewPopoverRootView: NSView {
    private let onPointerInsideChanged: (Bool) -> Void
    private var tracking: NSTrackingArea?

    init(onPointerInsideChanged: @escaping (Bool) -> Void) {
        self.onPointerInsideChanged = onPointerInsideChanged
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerInsideChanged(true) }
    override func mouseExited(with event: NSEvent) { onPointerInsideChanged(false) }
}
