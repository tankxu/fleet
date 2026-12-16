#if os(iOS)
import AVFoundation
import CMUXMobileCore
import UIKit

/// How touches drive the Mac's pointer.
public enum RemoteDesktopPointerMode: String, Sendable, CaseIterable {
    /// The screen is a trackpad: drag to move the pointer, tap to click where it is.
    case trackpad
    /// Touch what you want: tap clicks there, dragging drags there.
    case touch
}

/// The remote picture plus every gesture on it.
///
/// Gestures in both modes: two-finger drag scrolls, two-finger tap is a
/// right click, pinch zooms the picture on the phone (nothing is sent), and a
/// three-finger drag moves around a zoomed picture.
/// Trackpad mode: one-finger drag moves the pointer, tap clicks, and a long
/// press starts a drag that follows the finger. Touch mode: tap clicks at the
/// finger, one-finger drag drags there, and a long press is a right click.
@MainActor
final class RemoteDesktopCanvasView: UIView, UIGestureRecognizerDelegate {
    var mode: RemoteDesktopPointerMode = .trackpad
    var onInput: (([RemoteDesktopInputEvent]) -> Void)?
    let videoView = RemoteDesktopVideoView()

    /// The remote picture's size in pixels (sets the aspect-fit area that maps to the desktop).
    var pictureSize = CGSize(width: 16, height: 10) {
        didSet { setNeedsLayout() }
    }

    private var zoom: CGFloat = 1
    private var offset: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 1
    /// The pointer, as a fraction of the desktop.
    private var cursor = CGPoint(x: 0.5, y: 0.5)
    private var lastTap: (time: TimeInterval, point: CGPoint)?
    private var lastPanTranslation: CGPoint = .zero
    private var lastScrollTranslation: CGPoint = .zero
    private var lastViewportTranslation: CGPoint = .zero
    private var lastLongPressLocation: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        addSubview(videoView)
        installGestures()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        videoView.transform = .identity
        videoView.frame = bounds
        applyTransform()
    }

    // MARK: Gestures

    private func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let viewport = UIPanGestureRecognizer(target: self, action: #selector(handleViewport(_:)))
        viewport.minimumNumberOfTouches = 3
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        for recognizer in [tap, twoFingerTap, pan, scroll, viewport, longPress, pinch] as [UIGestureRecognizer] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        tap.require(toFail: twoFingerTap)
        pan.require(toFail: longPress)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Pinch-zoom and two-finger scrolling run together, like on a Mac trackpad.
        (gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (gestureRecognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let location = recognizer.location(in: self)
        if mode == .touch, let point = desktopPoint(location) {
            cursor = point
        }
        let now = ProcessInfo.processInfo.systemUptime
        var clicks = 1
        if let lastTap, now - lastTap.time < 0.4, hypot(location.x - lastTap.point.x, location.y - lastTap.point.y) < 30 {
            clicks = 2
        }
        lastTap = (now, location)
        click(.left, clickCount: clicks)
    }

    @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
        if mode == .touch, let point = desktopPoint(recognizer.location(in: self)) {
            cursor = point
        }
        click(.right, clickCount: 1)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch mode {
        case .trackpad:
            let translation = recognizer.translation(in: self)
            if recognizer.state == .began { lastPanTranslation = .zero }
            let delta = CGPoint(x: translation.x - lastPanTranslation.x, y: translation.y - lastPanTranslation.y)
            lastPanTranslation = translation
            moveCursor(by: delta, velocity: recognizer.velocity(in: self))
            onInput?([.pointerMove(x: cursor.x, y: cursor.y)])
        case .touch:
            guard let point = desktopPoint(recognizer.location(in: self)) else { return }
            cursor = point
            switch recognizer.state {
            case .began:
                onInput?([.pointerMove(x: point.x, y: point.y),
                          .pointerButton(button: .left, isDown: true, x: point.x, y: point.y, clickCount: 1)])
            case .changed:
                onInput?([.pointerMove(x: point.x, y: point.y)])
            default:
                onInput?([.pointerButton(button: .left, isDown: false, x: point.x, y: point.y, clickCount: 1)])
            }
        }
    }

    @objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: self)
        if recognizer.state == .began { lastScrollTranslation = .zero }
        let dx = translation.x - lastScrollTranslation.x
        let dy = translation.y - lastScrollTranslation.y
        lastScrollTranslation = translation
        guard dx != 0 || dy != 0 else { return }
        // Content follows the fingers, like natural scrolling on a trackpad.
        onInput?([.scroll(dx: dx * 2, dy: dy * 2)])
    }

    @objc private func handleViewport(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: self)
        if recognizer.state == .began { lastViewportTranslation = .zero }
        offset.x += translation.x - lastViewportTranslation.x
        offset.y += translation.y - lastViewportTranslation.y
        lastViewportTranslation = translation
        applyTransform()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        let location = recognizer.location(in: self)
        switch mode {
        case .touch:
            guard recognizer.state == .began, let point = desktopPoint(location) else { return }
            cursor = point
            click(.right, clickCount: 1)
        case .trackpad:
            switch recognizer.state {
            case .began:
                lastLongPressLocation = location
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onInput?([.pointerButton(button: .left, isDown: true, x: cursor.x, y: cursor.y, clickCount: 1)])
            case .changed:
                let delta = CGPoint(x: location.x - lastLongPressLocation.x, y: location.y - lastLongPressLocation.y)
                lastLongPressLocation = location
                moveCursor(by: delta, velocity: .zero)
                onInput?([.pointerMove(x: cursor.x, y: cursor.y)])
            default:
                onInput?([.pointerButton(button: .left, isDown: false, x: cursor.x, y: cursor.y, clickCount: 1)])
            }
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStartZoom = zoom
        case .changed:
            let anchor = recognizer.location(in: self)
            let newZoom = min(max(pinchStartZoom * recognizer.scale, 1), 5)
            // Keep the point under the fingers still while zooming.
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let ratio = newZoom / zoom
            offset.x = (offset.x - (anchor.x - center.x)) * ratio + (anchor.x - center.x)
            offset.y = (offset.y - (anchor.y - center.y)) * ratio + (anchor.y - center.y)
            zoom = newZoom
            applyTransform()
        default:
            if zoom < 1.05 {
                zoom = 1
                offset = .zero
            }
            applyTransform()
        }
    }

    // MARK: Geometry

    /// The area of the (untransformed) video view that shows the desktop.
    private var pictureRect: CGRect {
        AVMakeRect(aspectRatio: pictureSize, insideRect: videoView.bounds)
    }

    /// A point in this view mapped to a desktop fraction, or `nil` outside the picture.
    private func desktopPoint(_ location: CGPoint) -> CGPoint? {
        let inVideo = convert(location, to: videoView)
        let rect = pictureRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = (inVideo.x - rect.minX) / rect.width
        let y = (inVideo.y - rect.minY) / rect.height
        guard (-0.02...1.02).contains(x), (-0.02...1.02).contains(y) else { return nil }
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    private func moveCursor(by delta: CGPoint, velocity: CGPoint) {
        let rect = pictureRect
        guard rect.width > 0, rect.height > 0 else { return }
        // Pointer acceleration: slow drags are precise, fast flicks cover the screen.
        let speed = hypot(velocity.x, velocity.y)
        let gain = min(1.0 + speed / 900, 3.0) / zoom
        cursor.x = min(max(cursor.x + delta.x * gain / rect.width, 0), 1)
        cursor.y = min(max(cursor.y + delta.y * gain / rect.height, 0), 1)
        keepCursorVisible()
    }

    /// When zoomed in, scrolls the picture so the pointer stays on screen.
    private func keepCursorVisible() {
        guard zoom > 1 else { return }
        let rect = pictureRect
        let inVideo = CGPoint(x: rect.minX + cursor.x * rect.width, y: rect.minY + cursor.y * rect.height)
        let onScreen = videoView.convert(inVideo, to: self)
        let margin: CGFloat = 40
        if onScreen.x < margin { offset.x += margin - onScreen.x }
        if onScreen.x > bounds.width - margin { offset.x -= onScreen.x - (bounds.width - margin) }
        if onScreen.y < margin { offset.y += margin - onScreen.y }
        if onScreen.y > bounds.height - margin { offset.y -= onScreen.y - (bounds.height - margin) }
        applyTransform()
    }

    private func applyTransform() {
        // Never let the picture leave the screen entirely.
        let limitX = bounds.width * (zoom - 1) / 2
        let limitY = bounds.height * (zoom - 1) / 2
        offset.x = min(max(offset.x, -limitX), limitX)
        offset.y = min(max(offset.y, -limitY), limitY)
        videoView.transform = CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: zoom, y: zoom)
    }

    private func click(_ button: RemoteDesktopMouseButton, clickCount: Int) {
        let x = cursor.x
        let y = cursor.y
        onInput?([
            .pointerMove(x: x, y: y),
            .pointerButton(button: button, isDown: true, x: x, y: y, clickCount: clickCount),
            .pointerButton(button: button, isDown: false, x: x, y: y, clickCount: clickCount),
        ])
    }
}
#endif
