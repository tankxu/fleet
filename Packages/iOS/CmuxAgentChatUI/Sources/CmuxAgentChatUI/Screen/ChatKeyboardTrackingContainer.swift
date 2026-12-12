#if os(iOS)
import SwiftUI

struct ChatKeyboardTrackingContainer<Transcript: View, Composer: View>: UIViewControllerRepresentable {
    let transcript: Transcript
    let composer: Composer
    let showsComposer: Bool

    func makeCoordinator() -> ChatKeyboardTrackingCoordinator {
        ChatKeyboardTrackingCoordinator()
    }

    func makeUIViewController(
        context: Context
    ) -> ChatKeyboardTrackingViewController<ChatKeyboardTrackedRoot<Transcript>, ChatKeyboardTrackedRoot<Composer>> {
        let controller = ChatKeyboardTrackingViewController(
            transcriptView: ChatKeyboardTrackedRoot(
                content: transcript,
                ignoredContainerEdges: [.top, .bottom],
                overlayGeometry: context.coordinator.overlayGeometry
            ),
            composerView: ChatKeyboardTrackedRoot(content: composer),
            showsComposer: showsComposer
        )
        controller.transcriptOverlayGeometry = context.coordinator.overlayGeometry
        controller.transcriptView = trackedTranscriptRoot(for: controller)
        return controller
    }

    func updateUIViewController(
        _ uiViewController: ChatKeyboardTrackingViewController<ChatKeyboardTrackedRoot<Transcript>, ChatKeyboardTrackedRoot<Composer>>,
        context: Context
    ) {
        // The transcript and composer live in nested hosting controllers that
        // read their scheme from UIKit traits, not from this view's SwiftUI
        // environment. Forward the scheme so a host that draws the chat over
        // its own background (e.g. the terminal theme) gets matching bubbles.
        uiViewController.traitOverrides.userInterfaceStyle =
            context.environment.colorScheme == .dark ? .dark : .light
        uiViewController.transcriptOverlayGeometry = context.coordinator.overlayGeometry
        uiViewController.transcriptView = trackedTranscriptRoot(for: uiViewController)
        uiViewController.composerView = ChatKeyboardTrackedRoot(content: composer)
        uiViewController.showsComposer = showsComposer
    }

    private func trackedTranscriptRoot(
        for controller: ChatKeyboardTrackingViewController<
            ChatKeyboardTrackedRoot<Transcript>,
            ChatKeyboardTrackedRoot<Composer>
        >
    ) -> ChatKeyboardTrackedRoot<Transcript> {
        ChatKeyboardTrackedRoot(
            content: transcript,
            ignoredContainerEdges: [.top, .bottom],
            overlayGeometry: controller.transcriptOverlayGeometry,
            onScrollButtonFrameChange: { [weak controller] frame in
                controller?.excludedKeyboardDismissFrame = frame
            }
        )
    }

}
#endif
