#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
public import SwiftUI
import UIKit

/// The full-screen remote desktop: the live picture, touch control, the
/// keyboard, and a small floating control strip.
public struct RemoteDesktopViewer: View {
    private let session: RemoteDesktopSession
    private let onClose: () -> Void

    @AppStorage("mobile.remoteDesktop.pointerMode") private var modeRaw = RemoteDesktopPointerMode.trackpad.rawValue
    @State private var isKeyboardVisible = false
    @State private var controlsExpanded = true
    @Environment(\.displayScale) private var displayScale

    /// - Parameters:
    ///   - session: The session to show; the viewer starts it and stops it when closed.
    ///   - onClose: Dismisses the viewer.
    public init(session: RemoteDesktopSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
    }

    private var mode: RemoteDesktopPointerMode {
        RemoteDesktopPointerMode(rawValue: modeRaw) ?? .trackpad
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                RemoteDesktopSurface(
                    session: session,
                    mode: mode,
                    isKeyboardVisible: $isKeyboardVisible
                )
                .ignoresSafeArea()

                statusOverlay
                controls
                    .padding(.top, 8)
                    .padding(.trailing, 12)
            }
            .task {
                await start(screenSize: geometry.size)
            }
        }
        .background(Color.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onDisappear {
            Task { await session.stop() }
        }
    }

    @ViewBuilder private var statusOverlay: some View {
        switch session.phase {
        case .starting:
            VStack(spacing: 12) {
                ProgressView().tint(.white)
                Text(L10n.string("mobile.remoteDesktop.connecting", defaultValue: "Connecting…"))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            endedCard(message)
        case let .ended(.some(message)):
            endedCard(message)
        case .ended(.none), .streaming:
            EmptyView()
        }
    }

    private func endedCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 34))
            Text(message)
                .multilineTextAlignment(.center)
            Button(L10n.string("mobile.remoteDesktop.close", defaultValue: "Close"), action: onClose)
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if controlsExpanded {
                if session.transport == .relayed {
                    Image(systemName: "tortoise.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityLabel(L10n.string(
                            "mobile.remoteDesktop.relayed",
                            defaultValue: "Slower connection: video goes through the paired connection"
                        ))
                        .padding(.horizontal, 4)
                }
                controlButton(
                    mode == .trackpad ? "hand.point.up.left" : "rectangle.and.hand.point.up.left",
                    label: mode == .trackpad
                        ? L10n.string("mobile.remoteDesktop.mode.trackpad", defaultValue: "Trackpad mode")
                        : L10n.string("mobile.remoteDesktop.mode.touch", defaultValue: "Touch mode")
                ) {
                    modeRaw = (mode == .trackpad ? RemoteDesktopPointerMode.touch : .trackpad).rawValue
                }
                controlButton("keyboard", label: L10n.string("mobile.remoteDesktop.keyboard", defaultValue: "Keyboard")) {
                    isKeyboardVisible.toggle()
                }
                controlButton("xmark", label: L10n.string("mobile.remoteDesktop.disconnect", defaultValue: "Disconnect")) {
                    onClose()
                }
            }
            controlButton(
                controlsExpanded ? "chevron.right" : "chevron.left",
                label: controlsExpanded
                    ? L10n.string("mobile.remoteDesktop.hideControls", defaultValue: "Hide controls")
                    : L10n.string("mobile.remoteDesktop.showControls", defaultValue: "Show controls")
            ) {
                withAnimation(.snappy) { controlsExpanded.toggle() }
            }
        }
        .padding(6)
        .background(.ultraThinMaterial.opacity(0.85), in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func controlButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 32, height: 32)
        }
        .foregroundStyle(.white)
        .accessibilityLabel(label)
    }

    private func start(screenSize: CGSize) async {
        let longSide = max(screenSize.width, screenSize.height)
        let shortSide = max(min(screenSize.width, screenSize.height), 1)
        // A picture bigger than the phone's screen only costs bandwidth.
        let maxPixelWidth = Int(longSide * displayScale)
        let maxPixelHeight = Int(shortSide * displayScale)
        // A virtual desktop takes the phone's landscape shape at a size where
        // Mac apps are usable; the Mac renders it at 2x, close to the phone's pixels.
        let virtualHeight = 600
        let virtualWidth = Int((Double(virtualHeight) * Double(longSide / shortSide)).rounded())
        let isVirtual = session.desktop.kind == .virtual
        await session.start(
            maxPixelWidth: maxPixelWidth,
            maxPixelHeight: maxPixelHeight,
            virtualPointWidth: isVirtual ? virtualWidth : nil,
            virtualPointHeight: isVirtual ? virtualHeight : nil
        )
    }
}

/// Hosts the UIKit pieces: the video canvas, the decoder and the hidden keyboard field.
private struct RemoteDesktopSurface: UIViewRepresentable {
    let session: RemoteDesktopSession
    let mode: RemoteDesktopPointerMode
    @Binding var isKeyboardVisible: Bool

    func makeUIView(context: Context) -> RemoteDesktopSurfaceView {
        let view = RemoteDesktopSurfaceView()
        let decoder = RemoteDesktopVideoDecoder(view: view.canvas.videoView)
        view.decoder = decoder
        decoder.onNeedsKeyframe = { [weak session] in session?.requestKeyframe() }
        session.onAccessUnit = { [weak decoder] data in decoder?.enqueue(accessUnit: data) }
        view.canvas.onInput = { [weak session] events in session?.send(events) }
        view.keyboard.onInput = { [weak session] events in session?.send(events) }
        view.onKeyboardHidden = { isKeyboardVisible = false }
        return view
    }

    func updateUIView(_ view: RemoteDesktopSurfaceView, context: Context) {
        view.canvas.mode = mode
        view.canvas.pictureSize = CGSize(width: session.pixelWidth, height: session.pixelHeight)
        if isKeyboardVisible, !view.keyboard.isFirstResponder {
            view.keyboard.becomeFirstResponder()
        } else if !isKeyboardVisible, view.keyboard.isFirstResponder {
            view.keyboard.resignFirstResponder()
        }
    }

    static func dismantleUIView(_ view: RemoteDesktopSurfaceView, coordinator: ()) {
        view.keyboard.resignFirstResponder()
    }
}

@MainActor
private final class RemoteDesktopSurfaceView: UIView {
    let canvas = RemoteDesktopCanvasView()
    let keyboard = RemoteDesktopKeyboardField()
    var decoder: RemoteDesktopVideoDecoder?
    var onKeyboardHidden: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addSubview(keyboard)
        addSubview(canvas)
        keyboard.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardDidHide), name: UIResponder.keyboardDidHideNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
    }

    @objc private func keyboardDidHide() {
        if !keyboard.isFirstResponder {
            onKeyboardHidden?()
        }
    }
}
#endif
