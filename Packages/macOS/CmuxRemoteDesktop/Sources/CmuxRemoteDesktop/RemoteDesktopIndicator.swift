import AppKit
import SwiftUI

enum RemoteDesktopText {
    static var virtualDisplayName: String {
        String(localized: "remoteDesktop.virtualDisplay.name", defaultValue: "Fleet Virtual Desktop", bundle: .module)
    }

    static var indicatorTitle: String {
        String(localized: "remoteDesktop.indicator.title", defaultValue: "Your iPhone is controlling this Mac", bundle: .module)
    }

    static var indicatorDisconnect: String {
        String(localized: "remoteDesktop.indicator.disconnect", defaultValue: "Disconnect", bundle: .module)
    }
}

/// A small always-on-top bar at the top of the main screen while any phone is
/// viewing or controlling the Mac, with a button that ends every session.
@MainActor
final class RemoteDesktopIndicator {
    var onDisconnect: (() -> Void)?
    private var panel: NSPanel?

    func update(isVisible: Bool) {
        if isVisible {
            show()
        } else {
            panel?.orderOut(nil)
            panel = nil
        }
    }

    private func show() {
        guard panel == nil else { return }
        let view = RemoteDesktopIndicatorView { [weak self] in self?.onDisconnect?() }
        let hosting = NSHostingView(rootView: view)
        hosting.frame.size = hosting.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 8))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct RemoteDesktopIndicatorView: View {
    let disconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .foregroundStyle(.white)
            Text(RemoteDesktopText.indicatorTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
            Button(RemoteDesktopText.indicatorDisconnect, action: disconnect)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.accentColor.opacity(0.92)))
        .fixedSize()
    }
}
