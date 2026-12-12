import AppKit
import Carbon.HIToolbox

/// ⌥⇧Space: shows or hides Chief from any app (Chief settings turn it off).
///
/// Its own Carbon hot key and handler, separate from Fleet's system-wide
/// "show Fleet" hot key: the handler only claims events carrying its own
/// signature and passes everything else on.
@MainActor
final class ChiefGlobalHotKey {
    static let shared = ChiefGlobalHotKey()

    private static let signature: OSType = 0x4348_4946 // "CHIF"
    private static let identifier: UInt32 = 1

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private init() {}

    /// Registers or unregisters the hot key to match the setting.
    func refresh() {
        if ChiefSettings.globalHotkey {
            register()
        } else {
            unregister()
        }
    }

    private func register() {
        guard hotKeyRef == nil else { return }
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey | shiftKey),
            EventHotKeyID(signature: Self.signature, id: Self.identifier),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr { hotKeyRef = ref }
    }

    private func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == ChiefGlobalHotKey.signature else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ChiefPanelController.shared.toggle(fromOutside: true) }
            }
            return noErr
        }, 1, &eventType, nil, &handlerRef)
    }
}
