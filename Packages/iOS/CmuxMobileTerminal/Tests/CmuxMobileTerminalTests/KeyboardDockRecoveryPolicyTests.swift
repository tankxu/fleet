import CoreGraphics
import Testing

@testable import CmuxMobileTerminal

@Suite("Keyboard dock recovery")
struct KeyboardDockRecoveryPolicyTests {
    @Test("a dock still laid out for a keyboard that is gone recovers")
    func staleKeyboardRecovers() {
        #expect(KeyboardDockRecoveryPolicy.shouldRecover(laidOutKeyboardHeight: 336, keyboardIsVisible: false))
    }

    @Test("a visible keyboard or a dock already at full height is left alone")
    func otherwiseNoRecovery() {
        #expect(!KeyboardDockRecoveryPolicy.shouldRecover(laidOutKeyboardHeight: 336, keyboardIsVisible: true))
        #expect(!KeyboardDockRecoveryPolicy.shouldRecover(laidOutKeyboardHeight: 0, keyboardIsVisible: false))
        #expect(!KeyboardDockRecoveryPolicy.shouldRecover(laidOutKeyboardHeight: 0.2, keyboardIsVisible: false))
    }
}
