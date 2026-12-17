#if os(iOS)
import CMUXMobileCore
import CmuxMobilePairedMac
import CmuxMobileRemoteDesktop
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
import SwiftUI
import UIKit

/// The Remote tab of Chief: every paired computer, and for the connected one
/// its desktops as cards. A card opens the full-screen viewer with control.
///
/// Each Mac offers its normal desktop and a virtual desktop. The virtual one
/// is a second screen the Mac creates only while it is being viewed, so it
/// never moves windows or the pointer on the Mac while nobody is looking.
struct RemoteDesktopListView: View {
    let store: CMUXMobileShellStore

    @State private var model = RemoteDesktopListModel()
    @State private var presented: RemoteDesktopPresentation?
    @State private var switchingMacID: String?
    /// True until this screen's own read of the paired list finishes.
    @State private var isLoadingComputers = true
    @Environment(\.remoteDesktopNetwork) private var network

    var body: some View {
        let computers = MacComputerSnapshot.snapshots(from: store).filter { !$0.isOlderDuplicate }
        let connectedID = store.connectedMacDeviceID
        let reconnectingID = reconnectingMacID
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if computers.isEmpty, showsLoadingInsteadOfEmpty {
                    // An empty list means nothing is paired only once this
                    // screen has read the paired list and no Mac is connected
                    // or being connected; until then say what is happening.
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(isConnectionInFlight
                            ? L10n.string("mobile.remoteDesktop.list.connecting", defaultValue: "Connecting…")
                            : L10n.string(
                                "mobile.remoteDesktop.list.loadingComputers",
                                defaultValue: "Loading your computers…"
                            ))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else if computers.isEmpty {
                    ContentUnavailableView(
                        L10n.string("mobile.remoteDesktop.list.noComputersTitle", defaultValue: "No Computers"),
                        systemImage: "display",
                        description: Text(L10n.string(
                            "mobile.remoteDesktop.list.noComputers",
                            defaultValue: "Pair a Mac to see and control its screen here."
                        ))
                    )
                    .padding(.top, 60)
                }
                ForEach(computers) { computer in
                    let isConnected = connectedID != nil
                        && (computer.deviceId == connectedID || computer.aliasIDs.contains(connectedID ?? ""))
                    let isReconnecting = !isConnected && reconnectingID != nil
                        && (computer.deviceId == reconnectingID || computer.aliasIDs.contains(reconnectingID ?? ""))
                    RemoteDesktopComputerSection(
                        snapshot: RemoteDesktopComputerSection.Snapshot(
                            title: computer.title,
                            isConnected: isConnected,
                            isSwitching: switchingMacID == computer.id || isReconnecting,
                            supportsRemoteDesktop: isConnected && store.supportsRemoteDesktop,
                            list: isConnected ? model.list : nil,
                            thumbnails: isConnected ? model.thumbnails : [:],
                            isLoading: isConnected && model.isLoading,
                            errorMessage: isConnected ? model.errorMessage : nil
                        ),
                        open: { desktop in open(desktop) },
                        connect: { connect(computer) },
                        retry: { Task { await model.refresh() } }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable {
            await store.loadPairedMacs()
            await model.refresh()
        }
        .task(id: store.connectedMacDeviceID ?? "") {
            // Re-read the paired list on every open and whenever the connected
            // Mac changes: the shared list can be stale or not yet loaded (it
            // used to need a pull to refresh before any computer showed).
            await store.loadPairedMacs()
            isLoadingComputers = false
        }
        .task(id: connectionKey) {
            await model.bind(store.makeRemoteDesktopSource())
        }
        .fullScreenCover(item: $presented, onDismiss: {
            Task {
                await model.refresh()
                // The Mac keeps the last picture once the stream has stopped,
                // which can land just after the first refresh.
                try? await Task.sleep(for: .milliseconds(800))
                await model.refresh()
            }
        }) { presentation in
            RemoteDesktopViewer(session: presentation.session) {
                presented = nil
            }
        }
        .accessibilityIdentifier("RemoteDesktopList")
    }

    private var connectionKey: String {
        "\(store.agentChatEventSourceIdentity)|\(store.supportsRemoteDesktop)|\(store.connectionState == .connected)"
    }

    /// Whether a connection to a Mac is being set up right now.
    private var isConnectionInFlight: Bool {
        store.connectionState != .connected
            && (store.isRecoveringConnection
                || store.isReconnectingStoredMac
                || store.macConnectionStatus == .reconnecting
                || !store.didFinishStoredMacReconnectAttempt)
    }

    /// An empty computer list is not "No Computers" while it is still loading,
    /// while a Mac is connected (the list just has not caught up), or while a
    /// connection is being set up.
    private var showsLoadingInsteadOfEmpty: Bool {
        isLoadingComputers
            || store.pairedMacLoadState == .notLoaded
            || store.connectedMacDeviceID != nil
            || isConnectionInFlight
    }

    /// The Mac the phone is reconnecting to right now (e.g. after coming back
    /// from the background), so its row says so instead of offering Connect.
    private var reconnectingMacID: String? {
        guard store.connectionState != .connected else { return nil }
        let inFlight = store.isRecoveringConnection
            || store.isReconnectingStoredMac
            || store.macConnectionStatus == .reconnecting
        guard inFlight else { return nil }
        return store.pairedMacs.first(where: { $0.isActive })?.macDeviceID
    }

    private func open(_ desktop: RemoteDesktopMobileDesktop) {
        guard let source = model.source else { return }
        presented = RemoteDesktopPresentation(
            session: RemoteDesktopSession(desktop: desktop, controller: source, network: network)
        )
    }

    private func connect(_ computer: MacComputerSnapshot) {
        switchingMacID = computer.id
        Task {
            await store.switchToMac(macDeviceID: computer.deviceId, instanceTag: computer.instanceTag)
            switchingMacID = nil
        }
    }
}

/// One viewer presentation; a new one per card tap.
private struct RemoteDesktopPresentation: Identifiable {
    let id = UUID()
    let session: RemoteDesktopSession
}

/// One computer and its desktops. Holds only values and closures (no store),
/// so it stays cheap to re-render.
private struct RemoteDesktopComputerSection: View {
    struct Snapshot: Equatable {
        var title: String
        var isConnected: Bool
        var isSwitching: Bool
        var supportsRemoteDesktop: Bool
        var list: RemoteDesktopMobileList?
        var thumbnails: [String: UIImage]
        var isLoading: Bool
        var errorMessage: String?
    }

    let snapshot: Snapshot
    let open: (RemoteDesktopMobileDesktop) -> Void
    let connect: () -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .foregroundStyle(.secondary)
                Text(snapshot.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if snapshot.isConnected {
                    Text(L10n.string("mobile.remoteDesktop.list.connected", defaultValue: "Connected"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                } else if snapshot.isSwitching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("mobile.remoteDesktop.list.connecting", defaultValue: "Connecting…"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button(L10n.string("mobile.remoteDesktop.list.connect", defaultValue: "Connect"), action: connect)
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            if snapshot.isConnected {
                connectedContent
            } else if snapshot.isSwitching {
                note(
                    L10n.string(
                        "mobile.remoteDesktop.list.connectingDetail",
                        defaultValue: "Connecting to this Mac. Its desktops will show here once it's connected."
                    ),
                    systemImage: "antenna.radiowaves.left.and.right"
                )
            }
        }
    }

    @ViewBuilder private var connectedContent: some View {
        if !snapshot.supportsRemoteDesktop {
            note(
                L10n.string(
                    "mobile.remoteDesktop.list.unsupported",
                    defaultValue: "Update Fleet on this Mac to use remote desktop."
                ),
                systemImage: "arrow.down.circle"
            )
        } else if let list = snapshot.list {
            if !list.canCaptureScreen {
                note(
                    L10n.string(
                        "mobile.remoteDesktop.list.needsScreenRecording",
                        defaultValue: "On the Mac, allow Fleet in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen Fleet."
                    ),
                    systemImage: "rectangle.dashed.badge.record"
                )
            }
            if !list.canControl {
                note(
                    L10n.string(
                        "mobile.remoteDesktop.list.needsAccessibility",
                        defaultValue: "On the Mac, let Fleet control the whole Mac in System Settings → Privacy & Security: System & App Protection Override with all apps (macOS 27.3 and later), Device Control and Data Access (macOS 27.0–27.2), or Accessibility (earlier). Then quit and reopen Fleet."
                    ),
                    systemImage: "hand.tap"
                )
            }
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)],
                alignment: .leading,
                spacing: 12
            ) {
                ForEach(list.desktops) { desktop in
                    RemoteDesktopCard(desktop: desktop, thumbnail: snapshot.thumbnails[desktop.id]) { open(desktop) }
                }
            }
        } else if let errorMessage = snapshot.errorMessage {
            HStack {
                note(errorMessage, systemImage: "exclamationmark.triangle")
                Button(L10n.string("mobile.remoteDesktop.list.retry", defaultValue: "Retry"), action: retry)
                    .controlSize(.small)
            }
        } else {
            VStack(spacing: 8) {
                ProgressView()
                Text(L10n.string("mobile.remoteDesktop.list.loadingDesktops", defaultValue: "Loading desktops…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func note(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

/// A desktop card: a screen-shaped tile with the desktop's name and state.
private struct RemoteDesktopCard: View {
    let desktop: RemoteDesktopMobileDesktop
    let thumbnail: UIImage?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                tile
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    // The badge sits on top without changing the tile's size, so
                    // cards in a row stay the same height and top-aligned.
                    .overlay(alignment: .topTrailing) {
                        if desktop.isStreaming {
                            Text(L10n.string("mobile.remoteDesktop.card.live", defaultValue: "Live"))
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.red, in: Capsule())
                                .foregroundStyle(.white)
                                .padding(6)
                        }
                    }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("RemoteDesktopCard-\(desktop.id)")
    }

    /// The last picture of the desktop when the Mac kept one, otherwise a placeholder.
    @ViewBuilder private var tile: some View {
        if let thumbnail {
            Color.black.overlay {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
            }
        } else {
            ZStack {
                LinearGradient(
                    colors: desktop.kind == .virtual
                        ? [Color.indigo.opacity(0.75), Color.purple.opacity(0.55)]
                        : [Color.blue.opacity(0.75), Color.teal.opacity(0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: desktop.kind == .virtual ? "rectangle.on.rectangle" : "display")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    private var title: String {
        switch desktop.kind {
        case .main:
            L10n.string("mobile.remoteDesktop.card.main", defaultValue: "Desktop")
        case .virtual:
            L10n.string("mobile.remoteDesktop.card.virtual", defaultValue: "Virtual Desktop")
        }
    }

    private var detail: String {
        switch desktop.kind {
        case .main:
            if desktop.pixelWidth > 0, desktop.pixelHeight > 0 {
                return "\(desktop.name) · \(desktop.pixelWidth)×\(desktop.pixelHeight)"
            }
            return desktop.name
        case .virtual:
            return L10n.string(
                "mobile.remoteDesktop.card.virtualDetail",
                defaultValue: "A separate screen, added only while you view it"
            )
        }
    }
}
#endif
