#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
import UIKit

/// The Mac's virtual key codes for the keys the phone sends by code.
struct RemoteDesktopKeyCode {
    static let returnKey = 36
    static let tab = 48
    static let space = 49
    static let delete = 51
    static let escape = 53
    static let forwardDelete = 117
    static let left = 123
    static let right = 124
    static let down = 125
    static let up = 126

    /// ANSI key codes for printable characters, used when a modifier is held
    /// (⌘C has to be a key press; the text "c" would just type a letter).
    static func code(for character: Character) -> Int? {
        let table: [Character: Int] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
            "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
            "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
            "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
            "`": 50, " ": space,
        ]
        return table[Character(character.lowercased())]
    }
}

/// A hidden text field that turns the iOS keyboard into Mac input.
///
/// It is a real text field so input methods (Chinese, Japanese, dictation)
/// work: text is sent once it is committed, never while it is still marked.
/// While a modifier is latched on the bar, a typed character is sent as a key
/// press with that modifier instead.
@MainActor
final class RemoteDesktopKeyboardField: UITextField, UITextFieldDelegate {
    var onInput: (([RemoteDesktopInputEvent]) -> Void)?
    private let bar = RemoteDesktopKeyBar()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .default
        returnKeyType = .default
        tintColor = .clear
        textColor = .clear
        alpha = 0.02
        bar.onKey = { [weak self] code in self?.sendKey(code) }
        bar.onDismiss = { [weak self] in self?.resignFirstResponder() }
        inputAccessoryView = bar
        addTarget(self, action: #selector(textChanged), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var keyCommands: [UIKeyCommand]? {
        // Hardware keyboards: arrows, Escape and Tab never reach the text field.
        let keys: [(String, Int)] = [
            (UIKeyCommand.inputUpArrow, RemoteDesktopKeyCode.up),
            (UIKeyCommand.inputDownArrow, RemoteDesktopKeyCode.down),
            (UIKeyCommand.inputLeftArrow, RemoteDesktopKeyCode.left),
            (UIKeyCommand.inputRightArrow, RemoteDesktopKeyCode.right),
            (UIKeyCommand.inputEscape, RemoteDesktopKeyCode.escape),
            ("\t", RemoteDesktopKeyCode.tab),
        ]
        return keys.map { input, code in
            let command = UIKeyCommand(
                title: "",
                action: #selector(hardwareKey(_:)),
                input: input,
                modifierFlags: [],
                propertyList: code
            )
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func hardwareKey(_ command: UIKeyCommand) {
        guard let code = command.propertyList as? Int else { return }
        sendKey(code)
    }

    override func deleteBackward() {
        // Deleting inside marked (composing) text belongs to the input method.
        if markedTextRange != nil {
            super.deleteBackward()
            return
        }
        sendKey(RemoteDesktopKeyCode.delete)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendKey(RemoteDesktopKeyCode.returnKey)
        return false
    }

    @objc private func textChanged() {
        guard markedTextRange == nil, let typed = text, !typed.isEmpty else { return }
        text = ""
        let modifiers = bar.takeModifiers()
        if modifiers.isEmpty {
            onInput?([.text(typed)])
            return
        }
        var events: [RemoteDesktopInputEvent] = []
        for character in typed {
            if let code = RemoteDesktopKeyCode.code(for: character) {
                events.append(.key(keyCode: code, isDown: true, modifiers: modifiers))
                events.append(.key(keyCode: code, isDown: false, modifiers: modifiers))
            } else {
                events.append(.text(String(character)))
            }
        }
        onInput?(events)
    }

    private func sendKey(_ code: Int) {
        let modifiers = bar.takeModifiers()
        onInput?([
            .key(keyCode: code, isDown: true, modifiers: modifiers),
            .key(keyCode: code, isDown: false, modifiers: modifiers),
        ])
    }
}

/// The bar above the keyboard: latching modifiers and the keys iOS lacks.
@MainActor
private final class RemoteDesktopKeyBar: UIInputView {
    var onKey: ((Int) -> Void)?
    var onDismiss: (() -> Void)?
    private var latched: RemoteDesktopModifiers = []
    private var modifierButtons: [(RemoteDesktopModifiers, UIButton)] = []

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 46), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false

        let modifiers: [(String, RemoteDesktopModifiers, String)] = [
            ("⌘", .command, L10n.string("mobile.remoteDesktop.key.command", defaultValue: "Command")),
            ("⌥", .option, L10n.string("mobile.remoteDesktop.key.option", defaultValue: "Option")),
            ("⌃", .control, L10n.string("mobile.remoteDesktop.key.control", defaultValue: "Control")),
            ("⇧", .shift, L10n.string("mobile.remoteDesktop.key.shift", defaultValue: "Shift")),
        ]
        for (glyph, modifier, label) in modifiers {
            let button = Self.button(glyph, label: label)
            button.addAction(UIAction { [weak self] _ in self?.toggle(modifier) }, for: .touchUpInside)
            modifierButtons.append((modifier, button))
            stack.addArrangedSubview(button)
        }
        let keys: [(String, Int, String)] = [
            ("esc", RemoteDesktopKeyCode.escape, L10n.string("mobile.remoteDesktop.key.escape", defaultValue: "Escape")),
            ("⇥", RemoteDesktopKeyCode.tab, L10n.string("mobile.remoteDesktop.key.tab", defaultValue: "Tab")),
            ("←", RemoteDesktopKeyCode.left, L10n.string("mobile.remoteDesktop.key.left", defaultValue: "Left arrow")),
            ("↑", RemoteDesktopKeyCode.up, L10n.string("mobile.remoteDesktop.key.up", defaultValue: "Up arrow")),
            ("↓", RemoteDesktopKeyCode.down, L10n.string("mobile.remoteDesktop.key.down", defaultValue: "Down arrow")),
            ("→", RemoteDesktopKeyCode.right, L10n.string("mobile.remoteDesktop.key.right", defaultValue: "Right arrow")),
        ]
        for (glyph, code, label) in keys {
            let button = Self.button(glyph, label: label)
            button.addAction(UIAction { [weak self] _ in self?.onKey?(code) }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        let dismiss = Self.button("", label: L10n.string("mobile.remoteDesktop.key.hideKeyboard", defaultValue: "Hide keyboard"))
        dismiss.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        dismiss.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        stack.addArrangedSubview(dismiss)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The latched modifiers for the next key; they release after one use, like sticky keys.
    func takeModifiers() -> RemoteDesktopModifiers {
        let modifiers = latched
        if !latched.isEmpty {
            latched = []
            refresh()
        }
        return modifiers
    }

    private func toggle(_ modifier: RemoteDesktopModifiers) {
        if latched.contains(modifier) {
            latched.remove(modifier)
        } else {
            latched.insert(modifier)
        }
        refresh()
    }

    private func refresh() {
        for (modifier, button) in modifierButtons {
            button.isSelected = latched.contains(modifier)
            button.backgroundColor = button.isSelected ? .tintColor : .secondarySystemBackground
        }
    }

    private static func button(_ title: String, label: String) -> UIButton {
        let button = UIButton(type: .custom)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.label, for: .normal)
        button.setTitleColor(.white, for: .selected)
        button.tintColor = .label
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        button.backgroundColor = .secondarySystemBackground
        button.layer.cornerRadius = 6
        button.accessibilityLabel = label
        return button
    }
}
#endif
