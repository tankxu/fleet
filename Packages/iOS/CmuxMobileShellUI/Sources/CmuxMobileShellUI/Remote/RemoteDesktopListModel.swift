#if os(iOS)
import CMUXMobileCore
import CmuxMobileRemoteDesktop
import CmuxMobileShell
import CmuxMobileSupport
import Foundation
import Observation
import UIKit

/// The connected Mac's desktops for the Remote tab.
@MainActor
@Observable
final class RemoteDesktopListModel {
    private(set) var list: RemoteDesktopMobileList?
    /// Each desktop's last picture, decoded once per load.
    private(set) var thumbnails: [String: UIImage] = [:]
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
            let list = try await source.list()
            self.list = list
            var thumbnails: [String: UIImage] = [:]
            for desktop in list.desktops {
                if let encoded = desktop.thumbnailBase64, let data = Data(base64Encoded: encoded),
                   let image = UIImage(data: data) {
                    thumbnails[desktop.id] = image
                }
            }
            self.thumbnails = thumbnails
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
