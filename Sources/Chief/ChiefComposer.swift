import AppKit
import Combine
import SwiftUI

/// Chief's text box: Return sends, Shift- or Option-Return adds a line.
///
/// An `NSTextView` rather than a SwiftUI field so an input method keeps
/// Return while it composes (pinyin, kana): AppKit only sends
/// `insertNewline:` to the delegate once the composition is committed.
struct ChiefComposer: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusRequests: AnyPublisher<Void, Never>
    var onSubmit: () -> Void
    /// Esc: an `NSTextView` would otherwise open word completion.
    var onEscape: () -> Void = {}
    /// Bumped by the panel after a send: empties the box even mid-composition.
    var clearToken = 0
    /// Cmd-V with files or an image on the pasteboard; returns whether it took them.
    var onPasteAttachments: (NSPasteboard) -> Bool = { _ in false }

    static let minHeight: CGFloat = 24
    static let maxHeight: CGFloat = 120

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let textView = ChiefComposerTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.placeholder = placeholder
        textView.onPasteAttachments = { [weak coordinator = context.coordinator] pasteboard in
            coordinator?.parent.onPasteAttachments(pasteboard) ?? false
        }
        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.subscribe(focusRequests)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ChiefComposerTextView else { return }
        if context.coordinator.lastClearToken != clearToken {
            context.coordinator.lastClearToken = clearToken
            context.coordinator.clear()
        } else if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            context.coordinator.updateHeight()
        }
        textView.placeholder = placeholder
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChiefComposer
        weak var textView: ChiefComposerTextView?
        private var cancellable: AnyCancellable?
        var lastClearToken: Int
        /// Set while ``clear()`` runs, so its own edits don't write text back.
        private var isClearing = false

        init(_ parent: ChiefComposer) {
            self.parent = parent
            lastClearToken = parent.clearToken
        }

        /// Empties the box after a send. A send clicked mid-composition (pinyin,
        /// kana) used to be skipped here, and committing that composition then
        /// wrote the sent text back into the binding.
        func clear() {
            guard let textView else { return }
            isClearing = true
            defer { isClearing = false }
            if textView.hasMarkedText() {
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }
            textView.string = ""
            textView.needsDisplay = true
            updateHeight()
        }

        func subscribe(_ requests: AnyPublisher<Void, Never>) {
            cancellable = requests.receive(on: DispatchQueue.main).sink { [weak self] in
                guard let textView = self?.textView else { return }
                textView.window?.makeFirstResponder(textView)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isClearing, let textView else { return }
            parent.text = textView.string
            updateHeight()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSTextView.complete(_:)) {
                parent.onEscape()
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            }
            return false
        }

        func updateHeight() {
            guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height + textView.textContainerInset.height * 2
            let height = min(max(used, ChiefComposer.minHeight), ChiefComposer.maxHeight)
            if abs(parent.height - height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = height }
            }
        }
    }
}

/// The composer's text view, with a placeholder drawn while it is empty.
final class ChiefComposerTextView: NSTextView {
    var placeholder = "" {
        didSet { if oldValue != placeholder { needsDisplay = true } }
    }
    /// Takes files or an image from the pasteboard instead of pasting text.
    var onPasteAttachments: ((NSPasteboard) -> Bool)?

    override func paste(_ sender: Any?) {
        if onPasteAttachments?(NSPasteboard.general) == true { return }
        super.paste(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5),
                             y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}
