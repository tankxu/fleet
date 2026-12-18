import AppKit
import CmuxTwins
import Combine
import SwiftUI

/// The floating Chief window.
///
/// A non-activating panel above Fleet's windows: clicking it never takes
/// "main window" away from the terminal the user works in. It can be dragged
/// anywhere (the position is remembered) and hides with Esc.
///
/// Auto-avoid: while it is open, the controller checks about once a second
/// where the user is working (the main window's first responder: the focused
/// terminal or browser) and, when the panel covers a meaningful part of it,
/// moves to the candidate spot that covers the least: the user's own spot
/// first, then the corners of that window. A drag sets the user's spot.
@MainActor
final class ChiefPanelController: NSObject, NSWindowDelegate {
    static let shared = ChiefPanelController()

    static let defaultSize = NSSize(width: 380, height: 540)
    static let minimumSize = NSSize(width: 300, height: 320)
    /// Overlap with the focused view, as a share of the panel, that makes it move.
    static let avoidThreshold: CGFloat = 0.12

    private var panel: ChiefPanel?
    private var avoidTimer: Timer?
    /// Where the user put the panel; avoidance returns here when it can.
    private var anchorFrame: NSRect?
    private var programmaticMove = false
    private var restoreFocusWindow: NSWindow?
    let focusRequests = PassthroughSubject<Void, Never>()
    /// The Twins page's model, built here (the panel's composition point) on first use.
    private(set) lazy var twinsModel = TwinsAdminModel(services: Self.makeTwinServices())

    var isVisible: Bool { panel?.isVisible == true }

    // MARK: Show and hide

    func toggle(fromOutside: Bool = false) {
        // Hide only when Chief already has the keyboard; otherwise bring it to the user.
        if let panel, panel.isVisible, panel.isKeyWindow, NSApp.isActive {
            hide()
        } else {
            show(activate: true, fromOutside: fromOutside)
        }
    }

    /// Shows the panel. `activate` makes it key so the user can type at once.
    func show(activate: Bool, fromOutside: Bool = false) {
        let panel = panel ?? makePanel()
        if fromOutside { NSApp.activate(ignoringOtherApps: true) }
        if !panel.isVisible {
            restoreFocusWindow = NSApp.mainWindow
            programmaticMove = true
            panel.setFrame(initialFrame(), display: false)
            programmaticMove = false
        }
        panel.orderFrontRegardless()
        if activate {
            panel.makeKey()
            focusRequests.send()
        }
        ChiefService.shared.isVisible = true
        startAvoiding()
        avoidNow(animated: false)
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        ChiefService.shared.isVisible = false
        stopAvoiding()
        // Give the keyboard back to the window the user came from.
        if let window = restoreFocusWindow ?? NSApp.mainWindow, window.isVisible {
            window.makeKey()
        }
    }

    /// Reopens the panel when it was open at the last quit.
    func restoreIfNeeded() {
        guard UserDefaults.standard.bool(forKey: ChiefSettings.wasOpenKey) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.show(activate: false)
        }
    }

    func rememberOpenStateForQuit() {
        UserDefaults.standard.set(isVisible, forKey: ChiefSettings.wasOpenKey)
    }

    // MARK: Panel

    private func makePanel() -> ChiefPanel {
        let panel = ChiefPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        Self.applyPinState(ChiefSettings.pinned, to: panel)
        panel.minSize = Self.minimumSize
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: ChiefPanelView(service: ChiefService.shared, controller: self, twins: twinsModel))
        host.sizingOptions = []
        panel.contentView = host
        if let saved = UserDefaults.standard.string(forKey: ChiefSettings.frameKey) {
            let frame = NSRectFromString(saved)
            if frame.width >= Self.minimumSize.width, frame.height >= Self.minimumSize.height {
                anchorFrame = frame
            }
        }
        self.panel = panel
        return panel
    }

    /// Twin admin services for this build. Tagged and dev builds get their own registry
    /// directory and keychain prefix (see `TwinAdminLocation`), never the release Fleet's.
    private static func makeTwinServices() -> TwinServices {
        TwinServices(
            location: TwinAdminLocation(bundleIdentifier: Bundle.main.bundleIdentifier,
                                        homeDirectory: FileManager.default.homeDirectoryForCurrentUser),
            tokenStore: KeychainTwinOwnerTokenStore(),
            runner: TwinProcessRunner(),
            logger: TwinOSLogger(),
            transport: TwinURLSessionTransport(),
            openTerminal: { directory in
                Task { @MainActor in
                    let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
                    NSWorkspace.shared.open([directory], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        )
    }

    /// Grows the panel (keeping its top-left corner) when a page needs more room than it has.
    func ensureMinimumContentSize(_ size: NSSize) {
        guard let panel, panel.frame.width < size.width || panel.frame.height < size.height else { return }
        var frame = panel.frame
        let top = frame.maxY
        frame.size.width = max(frame.width, size.width)
        frame.size.height = max(frame.height, size.height)
        frame.origin.y = top - frame.height
        if let visible = panel.screen?.visibleFrame {
            frame.origin.x = min(frame.origin.x, visible.maxX - frame.width)
            frame.origin.y = max(frame.origin.y, visible.minY)
        }
        panel.setFrame(frame, display: true, animate: true)
    }

    /// The saved frame when it is still on a screen, else the bottom-right
    /// corner of the main window.
    private func initialFrame() -> NSRect {
        if let anchorFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(anchorFrame) }) {
            return anchorFrame
        }
        let size = anchorFrame?.size ?? Self.defaultSize
        let area = NSApp.mainWindow?.frame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(x: area.maxX - size.width - 20, y: area.minY + 20, width: size.width, height: size.height)
    }

    // MARK: Pin

    /// Pins or unpins the window and remembers the choice across launches.
    func setPinned(_ pinned: Bool) {
        UserDefaults.standard.set(pinned, forKey: ChiefSettings.pinnedKey)
        guard let panel else { return }
        Self.applyPinState(pinned, to: panel)
        if pinned, panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Unpinned, the window floats over Fleet only: it hides when Fleet is not
    /// the active app and follows the user to the active Space. Pinned, it
    /// stays in front everywhere: it survives Fleet being hidden (`canHide`) or
    /// deactivated, shows on every Space and over full-screen apps, and sits
    /// still during Mission Control.
    static func applyPinState(_ pinned: Bool, to panel: NSWindow) {
        panel.level = pinned ? pinnedLevel : .floating
        panel.hidesOnDeactivate = !pinned
        panel.canHide = !pinned
        panel.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            : [.fullScreenAuxiliary, .moveToActiveSpace]
    }

    /// Above other apps' floating panels; the image viewer Chief opens sits one higher.
    nonisolated static let pinnedLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    // MARK: NSWindowDelegate

    /// Unread counting and the board's Chief badge follow whether the window
    /// is really on screen, not just whether ``show`` or ``hide`` ran last: the
    /// system also hides it (Fleet deactivated while unpinned, another Space,
    /// a restore that never reached the screen).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let panel else { return }
        let onScreen = panel.isVisible && panel.occlusionState.contains(.visible)
        if ChiefService.shared.isVisible != onScreen {
            ChiefService.shared.isVisible = onScreen
        }
    }

    func windowDidMove(_ notification: Notification) {
        recordUserFrame()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        recordUserFrame()
    }

    private func recordUserFrame() {
        guard let panel, !programmaticMove else { return }
        anchorFrame = panel.frame
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: ChiefSettings.frameKey)
    }

    // MARK: Auto-avoid

    private func startAvoiding() {
        guard avoidTimer == nil else { return }
        let timer = Timer(timeInterval: 0.8, repeats: true) { _ in
            MainActor.assumeIsolated { ChiefPanelController.shared.avoidNow(animated: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        avoidTimer = timer
    }

    private func stopAvoiding() {
        avoidTimer?.invalidate()
        avoidTimer = nil
    }

    /// Moves the panel off the focused view when it covers it.
    func avoidNow(animated: Bool) {
        guard ChiefSettings.autoAvoid, let panel, panel.isVisible,
              // Never move under the user's pointer or while they type in it.
              !panel.isKeyWindow || !panel.frame.contains(NSEvent.mouseLocation),
              NSEvent.pressedMouseButtons == 0,
              let window = workWindow(), let focus = focusedRect(in: window) else { return }
        let current = panel.frame
        guard Self.overlapShare(current, focus) > Self.avoidThreshold || anchorIsFreeAndElsewhere(focus: focus) else { return }
        let target = Self.bestFrame(size: current.size, avoiding: focus, within: window.frame,
                                    screen: (window.screen ?? NSScreen.main)?.visibleFrame,
                                    anchor: anchorFrame)
        guard target != current, target.origin.distance(to: current.origin) > 4 else { return }
        programmaticMove = true
        panel.setFrame(target, display: true, animate: animated)
        programmaticMove = false
    }

    /// Whether the user's own spot no longer covers the focus while the panel sits elsewhere.
    private func anchorIsFreeAndElsewhere(focus: NSRect) -> Bool {
        guard let anchorFrame, let panel else { return false }
        return panel.frame.origin.distance(to: anchorFrame.origin) > 4
            && Self.overlapShare(anchorFrame, focus) <= Self.avoidThreshold
    }

    /// The Fleet window the user works in (never the panel itself).
    private func workWindow() -> NSWindow? {
        let candidates = [NSApp.mainWindow, restoreFocusWindow] + NSApp.orderedWindows
        return candidates.compactMap { $0 }.first { window in
            window !== panel && window.isVisible && !(window is NSPanel) && window.canBecomeMain
        }
    }

    /// The screen rect of what the user works in: the main window's first
    /// responder, widened to its enclosing scroll view (a terminal pane).
    private func focusedRect(in window: NSWindow) -> NSRect? {
        guard var view = window.firstResponder as? NSView, view.window === window else { return nil }
        if let scroll = view.enclosingScrollView { view = scroll }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        let clipped = rect.intersection(window.frame)
        guard clipped.width > 40, clipped.height > 40 else { return nil }
        return clipped
    }

    nonisolated static func overlapShare(_ panel: NSRect, _ focus: NSRect) -> CGFloat {
        let overlap = panel.intersection(focus)
        guard !overlap.isNull, panel.width > 0, panel.height > 0 else { return 0 }
        return (overlap.width * overlap.height) / (panel.width * panel.height)
    }

    /// The candidate frame covering the least of `focus`: the anchor first
    /// (it wins ties), then the window's four corners, all kept on screen.
    nonisolated static func bestFrame(size: NSSize, avoiding focus: NSRect, within window: NSRect,
                                      screen: NSRect?, anchor: NSRect?) -> NSRect {
        let inset: CGFloat = 16
        var candidates: [NSRect] = []
        if let anchor { candidates.append(NSRect(origin: anchor.origin, size: size)) }
        let corners = [
            NSPoint(x: window.maxX - size.width - inset, y: window.minY + inset),
            NSPoint(x: window.maxX - size.width - inset, y: window.maxY - size.height - inset - 28),
            NSPoint(x: window.minX + inset, y: window.minY + inset),
            NSPoint(x: window.minX + inset, y: window.maxY - size.height - inset - 28),
        ]
        candidates += corners.map { NSRect(origin: $0, size: size) }
        // Just outside the window, when the screen has room beside it.
        if let screen {
            candidates.append(NSRect(x: window.maxX + 8, y: window.minY + inset, width: size.width, height: size.height))
            candidates.append(NSRect(x: window.minX - size.width - 8, y: window.minY + inset, width: size.width, height: size.height))
            candidates = candidates.map { clamp($0, to: screen) }
        }
        var best = candidates[0]
        var bestShare = overlapShare(best, focus)
        for candidate in candidates.dropFirst() {
            let share = overlapShare(candidate, focus)
            if share < bestShare - 0.02 {
                best = candidate
                bestShare = share
            }
        }
        return best
    }

    nonisolated static func clamp(_ rect: NSRect, to screen: NSRect) -> NSRect {
        var rect = rect
        rect.origin.x = min(max(rect.origin.x, screen.minX), screen.maxX - rect.width)
        rect.origin.y = min(max(rect.origin.y, screen.minY), screen.maxY - rect.height)
        return rect
    }

#if DEBUG
    var debugFrame: NSRect { panel?.frame ?? .zero }

    var debugPinState: [String: Any] {
        [
            "pinned": ChiefSettings.pinned,
            "visible": panel?.isVisible ?? false,
            "on_active_space": panel?.isOnActiveSpace ?? false,
            "level": panel?.level.rawValue ?? NSNull(),
            "hides_on_deactivate": panel?.hidesOnDeactivate ?? NSNull(),
            "can_hide": panel?.canHide ?? NSNull(),
            "joins_all_spaces": panel?.collectionBehavior.contains(.canJoinAllSpaces) ?? false,
            "full_screen_auxiliary": panel?.collectionBehavior.contains(.fullScreenAuxiliary) ?? false,
            "window_number": panel?.windowNumber ?? NSNull(),
        ]
    }

    func debugSnapshotPNG() -> Data? {
        guard let view = panel?.contentView, panel?.isVisible == true else { return nil }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
#endif

    // MARK: Actions from the view

    /// Selects a workspace in its window and brings that window forward.
    func showWorkspace(_ workspaceID: String) {
        guard let uuid = UUID(uuidString: workspaceID),
              let (workspace, manager) = ChiefFleetSnapshot.workspace(id: uuid) else { return }
        manager.selectWorkspace(workspace)
        if let app = AppDelegate.shared, let windowID = app.windowId(for: manager),
           let window = app.mainWindow(for: windowID) {
            window.makeKeyAndOrderFront(nil)
            restoreFocusWindow = window
        }
    }
}

/// The Chief panel: hides on Esc and takes the keyboard for its text box.
final class ChiefPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private extension NSPoint {
    func distance(to other: NSPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}
