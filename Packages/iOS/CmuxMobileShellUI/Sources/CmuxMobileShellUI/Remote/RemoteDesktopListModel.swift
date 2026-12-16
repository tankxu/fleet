#if os(iOS)
import CMUXMobileCore
import CmuxMobileRemoteDesktop
import CmuxMobileShell
import CmuxMobileSupport
import Foundation
import Observation

/// The connected Mac's desktops for the Remote tab.
@MainActor
@Observable
final class RemoteDesktopListModel {
    private(set) var list: RemoteDesktopMobileList?
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    @ObservationIgnored private(set) var source: MobileRemoteDesktopSource?

    /// Binds to a new connection's source (or none) and loads its desktops.
    func bind(_ source: MobileRemoteDesktopSource?) async {
        self.source = source
        list = nil
        errorMessage = nil
        await refresh()
    }

    func refresh() async {
        guard let source else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            list = try await source.list()
            errorMessage = nil
        } catch {
            errorMessage = L10n.string(
                "mobile.remoteDesktop.list.loadFailed",
                defaultValue: "Couldn't load this Mac's desktops."
            )
        }
    }
}
#endif
