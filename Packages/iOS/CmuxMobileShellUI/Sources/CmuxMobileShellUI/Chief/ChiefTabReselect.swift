#if os(iOS)
import SwiftUI
import UIKit

/// A re-tap of the already-selected Chief tab.
struct ChiefTabReselect: Equatable {
    /// Increases with every re-tap.
    var count = 0
    /// Whether the system went on to scroll the tab to the top (the re-tap was
    /// not intercepted), so the chat has to wait for that scroll to settle.
    var systemScrollsToTop = false
}

extension EnvironmentValues {
    @Entry var chiefTabReselect = ChiefTabReselect()
}

/// Turns off `scrollsToTop` on the enclosing scroll view, which drives the
/// status-bar tap's jump to the top.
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

/// Stops the tab bar's own handling of a re-tap on the tab that hosts this
/// view (UIKit scrolls the tab's scroll view to the top, which in a chat is the
/// oldest message) and reports the re-tap instead. A re-tap still pops a pushed
/// navigation stack back to its root as usual.
///
/// The tab bar controller's delegate belongs to SwiftUI, so this wraps it: the
/// wrapper answers only the should-select questions and forwards everything
/// else to SwiftUI's delegate.
struct TabReselectInterceptor: UIViewRepresentable {
    let onReselect: () -> Void

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onReselect = onReselect
        uiView.install()
    }

    final class ProbeView: UIView {
        var onReselect: () -> Void = {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        func install() {
            guard window != nil, let tabBarController = enclosingTabBarController() else { return }
            TabReselectDelegateProxy.install(on: tabBarController, probe: self)
        }

        private func enclosingTabBarController() -> UITabBarController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let tabBarController = current as? UITabBarController { return tabBarController }
                responder = current.next
            }
            return nil
        }
    }
}

@MainActor
private final class TabReselectDelegateProxy: NSObject, UITabBarControllerDelegate {
    private static var associationKey: UInt8 = 0

    /// SwiftUI's delegate. Read from the nonisolated forwarding overrides, which
    /// UIKit calls on the main thread.
    nonisolated(unsafe) private weak var original: (any UITabBarControllerDelegate)?
    private var probes = NSHashTable<TabReselectInterceptor.ProbeView>.weakObjects()

    private init(original: (any UITabBarControllerDelegate)?) {
        self.original = original
    }

    /// Puts the proxy in front of the controller's delegate, again if SwiftUI
    /// has since replaced it, and registers `probe`'s tab.
    static func install(on tabBarController: UITabBarController, probe: TabReselectInterceptor.ProbeView) {
        let proxy: TabReselectDelegateProxy
        if let existing = objc_getAssociatedObject(tabBarController, &associationKey) as? TabReselectDelegateProxy {
            proxy = existing
        } else {
            proxy = TabReselectDelegateProxy(original: tabBarController.delegate)
            // The delegate property is weak; the controller keeps the proxy alive.
            objc_setAssociatedObject(tabBarController, &associationKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        proxy.probes.add(probe)
        if tabBarController.delegate !== proxy {
            if let current = tabBarController.delegate { proxy.original = current }
            // Setting the delegate makes UIKit re-read which methods it answers.
            tabBarController.delegate = proxy
        }
    }

    // MARK: Interception

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tabBarController.selectedTab === tab, let viewController = tab.viewController,
           interceptReselect(of: viewController) {
            return false
        }
        return original?.tabBarController?(tabBarController, shouldSelectTab: tab) ?? true
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if tabBarController.selectedViewController === viewController, interceptReselect(of: viewController) {
            return false
        }
        return original?.tabBarController?(tabBarController, shouldSelect: viewController) ?? true
    }

    /// Reports the re-tap and returns true when `viewController` hosts a probe
    /// and has nothing pushed to pop.
    private func interceptReselect(of viewController: UIViewController) -> Bool {
        guard viewController.isViewLoaded, !Self.hasPushedScreen(viewController),
              let probe = probes.allObjects.first(where: { $0.isDescendant(of: viewController.view) })
        else { return false }
        probe.onReselect()
        return true
    }

    private static func hasPushedScreen(_ viewController: UIViewController) -> Bool {
        if let navigation = viewController as? UINavigationController, navigation.viewControllers.count > 1 {
            return true
        }
        return viewController.children.contains { hasPushedScreen($0) }
    }

    // MARK: Forwarding

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original, original.responds(to: aSelector) { return original }
        return super.forwardingTarget(for: aSelector)
    }
}
#endif
