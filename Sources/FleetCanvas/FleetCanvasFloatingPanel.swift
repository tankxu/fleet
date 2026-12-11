import AppKit
import SwiftUI

/// Floats SwiftUI content over the bottom center of the view it is attached to,
/// above everything else in the window.
///
/// Terminals render in a portal layer that sits above the window's SwiftUI
/// content, so an ordinary overlay laid over a card would be hidden behind the
/// card's terminal. A borderless child window always draws above its parent's
/// content and moves with it, so the content can float over the cards without
/// taking any layout space from them.
struct FleetCanvasFloatingPanel<Content: View>: NSViewRepresentable {
    let bottomInset: CGFloat
    let content: Content

    init(bottomInset: CGFloat, @ViewBuilder content: () -> Content) {
        self.bottomInset = bottomInset
        self.content = content()
    }

    func makeNSView(context: Context) -> FleetCanvasFloatingPanelAnchorView<Content> {
        FleetCanvasFloatingPanelAnchorView(rootView: content, bottomInset: bottomInset)
    }

    func updateNSView(_ nsView: FleetCanvasFloatingPanelAnchorView<Content>, context: Context) {
        nsView.update(rootView: content, bottomInset: bottomInset)
    }

    static func dismantleNSView(_ nsView: FleetCanvasFloatingPanelAnchorView<Content>, coordinator: ()) {
        nsView.detachPanel()
    }
}

/// Transparent view covering the area to float over. Owns the panel and keeps
/// it parked at its bottom center.
final class FleetCanvasFloatingPanelAnchorView<Content: View>: NSView {
    private let hostingView: NSHostingView<Content>
    private let panel: FleetCanvasFloatingNSPanel
    private var bottomInset: CGFloat
    private var windowObservers: [NSObjectProtocol] = []

    init(rootView: Content, bottomInset: CGFloat) {
        hostingView = NSHostingView(rootView: rootView)
        self.bottomInset = bottomInset
        panel = FleetCanvasFloatingNSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init(frame: .zero)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.contentView = hostingView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Clicks pass through to the board; only the panel takes input.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(rootView: Content, bottomInset: CGFloat) {
        hostingView.rootView = rootView
        self.bottomInset = bottomInset
        reposition()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        guard let window else {
            detachPanel()
            return
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didChangeScreenNotification] {
            windowObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reposition() }
                }
            )
        }
        reposition()
    }

    override func layout() {
        super.layout()
        reposition()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reposition()
    }

    func detachPanel() {
        if let parent = panel.parent {
            parent.removeChildWindow(panel)
        }
        panel.orderOut(nil)
    }

    private func reposition() {
        guard let window, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else {
            detachPanel()
            return
        }
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let anchorInWindow = convert(bounds, to: nil)
        let anchorOnScreen = window.convertToScreen(anchorInWindow)
        let origin = NSPoint(
            x: (anchorOnScreen.midX - size.width / 2).rounded(),
            y: (anchorOnScreen.minY + bottomInset).rounded()
        )
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }
}

/// Panel that never takes key status, so clicking a page keeps keyboard focus
/// in the terminal the user was typing into.
final class FleetCanvasFloatingNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
