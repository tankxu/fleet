#if os(iOS)
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Increases each time the already-selected Chief tab is tapped again.
    @Entry var chiefTabReselectCount = 0
}

/// Turns off `scrollsToTop` on the enclosing scroll view, which drives both the
/// status-bar tap and the tab bar's re-tap jump to the top.
struct ScrollsToTopDisabler: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView { ProbeView() }
    func updateUIView(_ uiView: ProbeView, context: Context) { uiView.disableEnclosingScrollsToTop() }

    final class ProbeView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            disableEnclosingScrollsToTop()
        }

        func disableEnclosingScrollsToTop() {
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    scrollView.scrollsToTop = false
                    return
                }
                view = current.superview
            }
        }
    }
}
#endif
