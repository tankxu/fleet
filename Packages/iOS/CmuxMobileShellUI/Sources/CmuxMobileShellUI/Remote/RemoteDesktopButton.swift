#if os(iOS)
import CmuxMobileShell
import CmuxMobileSupport
import SwiftUI

/// The floating Remote button on the Workspaces tab: opens the remote desktop list.
struct RemoteDesktopButton: View {
    let action: () -> Void
    var diameter: CGFloat = 52

    var body: some View {
        Button(action: action) {
            Image(systemName: "display")
                .font(.system(size: 21, weight: .semibold))
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .mobileGlassPill()
        .accessibilityLabel(L10n.string("mobile.remoteDesktop.button.accessibilityLabel", defaultValue: "Remote Desktop"))
        .accessibilityIdentifier("MobileRemoteDesktopButton")
    }
}

/// The remote desktop list as a sheet, for the Workspaces tab's Remote button.
struct RemoteDesktopSheet: View {
    let store: CMUXMobileShellStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RemoteDesktopListView(store: store)
                .navigationTitle(L10n.string("mobile.chief.tab.remote", defaultValue: "Remote"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.string("mobile.remoteDesktop.close", defaultValue: "Close")) { dismiss() }
                    }
                }
        }
    }
}
#endif
