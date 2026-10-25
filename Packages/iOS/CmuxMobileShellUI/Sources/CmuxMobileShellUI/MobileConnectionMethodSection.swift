#if os(iOS)
import CmuxMobileShellModel
import CmuxMobileSupport
import SwiftUI

/// The Auto-Connect vs Tailscale connection-method choice, shared by Settings
/// and (through the same store) onboarding. Choosing Tailscale surfaces the
/// pairing-code scanner entry, because a user-entered code is what authorizes
/// each Mac's Tailscale destination.
///
/// When the store disallows Auto-Connect (Fleet), there is no choice to make:
/// the picker is hidden and only the scanner entry remains.
struct MobileConnectionMethodSection: View {
    @Bindable var store: MobileConnectionMethodStore
    let hasUsableTailscaleAuthorization: Bool
    let startPairingScanner: (() -> Void)?

    var body: some View {
        Section {
            if store.allowsAutomatic {
                methodPicker
            }
            if store.method == .tailscale, startPairingScanner != nil {
                Button {
                    startPairingScanner?()
                } label: {
                    Label(
                        L10n.string(
                            "mobile.settings.connectionMethod.scanCode",
                            defaultValue: "Scan Pairing Code"
                        ),
                        systemImage: "qrcode.viewfinder"
                    )
                }
                .accessibilityIdentifier("MobileSettingsTailscaleScanButton")
            }
        } footer: {
            Text(footerText)
        }
    }

    private var methodPicker: some View {
        Picker(
            L10n.string(
                "mobile.settings.connectionMethod",
                defaultValue: "Connection Method"
            ),
            selection: $store.method
        ) {
            Text(L10n.string(
                "mobile.settings.connectionMethod.automatic",
                defaultValue: "Auto-Connect"
            ))
            .tag(MobileConnectionMethod.automatic)
            .accessibilityIdentifier("MobileSettingsConnectionMethodAutomatic")
            Text(L10n.string(
                "mobile.settings.connectionMethod.tailscale",
                defaultValue: "Tailscale Only"
            ))
            .tag(MobileConnectionMethod.tailscale)
            .accessibilityIdentifier("MobileSettingsConnectionMethodTailscale")
        }
        .accessibilityIdentifier("MobileSettingsConnectionMethod")
        .onChange(of: store.method) { previousMethod, method in
            guard previousMethod != .tailscale,
                  method == .tailscale,
                  !hasUsableTailscaleAuthorization else { return }
            startPairingScanner?()
        }
    }

    private var footerText: String {
        if !store.allowsAutomatic {
            return L10n.string(
                "mobile.settings.connectionMethod.pairedOnlyFooter",
                defaultValue: """
                Fleet connects only to Macs you pair by scanning their pairing code in this app, over Tailscale \
                or the local network. After pairing, it reconnects to that Mac on its own.
                """
            )
        }
        switch store.method {
        case .automatic:
            return L10n.string(
                "mobile.settings.connectionMethod.automaticFooter",
                defaultValue: "Requires Fleet 0.64.20 or later on your Mac. Connects automatically over an authenticated, end-to-end encrypted connection."
            )
        case .tailscale:
            return L10n.string(
                "mobile.settings.connectionMethod.tailscaleFooter",
                defaultValue: """
                Works with cmux 0.64.17 or later on your Mac. Install Tailscale on both devices, join the same \
                network, then scan the Mac's pairing code once. cmux stays disconnected until that local \
                authorization exists.
                """
            )
        }
    }
}
#endif
