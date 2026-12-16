#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Chief tab: Fleet's chat agent on the connected Mac, readable and
/// writable from the phone.
///
/// Shows the same conversation as the Chief window on the Mac, live, and lets
/// the user send messages, answer approval cards, tap a reply's choice
/// buttons and stop a running turn.
struct ChiefChatView: View {
    let store: CMUXMobileShellStore

    @State private var model = ChiefChatModel()
    @State private var tasksModel = ChiefTasksModel()
    @State private var section: Section = .chat

    private enum Section: Hashable {
        case chat
        case tasks
        /// The paired computers' desktops, viewable and controllable.
        case remote
    }
    @State private var composerText = ""
    /// Bumped on send to rebuild the field: a fresh field carries no input-method
    /// composition or pending autocorrection that could write the sent text back.
    @State private var composerResetToken = 0
    @FocusState private var composerFocused: Bool
    @State private var showsPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    /// Starts at the latest message; a Chief tab re-tap returns here.
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chiefTabReselect) private var tabReselect
    /// A Chief tab re-tap is waiting for SwiftUI's own scroll-to-top to settle.
    @State private var returnsToLatestAfterRetap = false
    /// Whether the latest message is in view; new rows and Chief's draft keep it
    /// there, but never pull the user down from older messages they are reading.
    @State private var followsLatest = true
    /// Whether the bottom is in view right now (geometry, updated on every change).
    @State private var isNearBottom = true

    var body: some View {
        NavigationStack {
            Group {
                if section == .remote {
                    RemoteDesktopListView(store: store)
                } else if section == .tasks, store.supportsChiefTasks {
                    ChiefTasksListView(tasks: tasksModel.tasks, isLoaded: tasksModel.isLoaded)
                } else {
                    content
                }
            }
                .navigationTitle(L10n.string("mobile.chief.title", defaultValue: "Chief"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // Remote lists every paired computer, so the picker shows even
                    // while disconnected; Tasks needs the connected Mac's support.
                    ToolbarItem(placement: .principal) {
                        sectionPicker
                    }
                    if section == .chat, model.transcript.isRunning {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                Task { await model.stop() }
                            } label: {
                                Image(systemName: "stop.circle")
                            }
                            .accessibilityLabel(L10n.string("mobile.chief.stop", defaultValue: "Stop"))
                            .accessibilityIdentifier("ChiefStopButton")
                        }
                    }
                }
        }
        .task(id: connectionKey) {
            guard let source = store.makeChiefSource() else {
                model.detach()
                return
            }
            await model.run(source: source)
        }
        .task(id: connectionKey) {
            guard store.supportsChiefTasks, let source = store.makeChiefSource() else { return }
            await tasksModel.run(source: source)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.refresh() }
        }
    }

    private var sectionPicker: some View {
        Picker(selection: $section) {
            Text(L10n.string("mobile.chief.tab.chat", defaultValue: "Chat")).tag(Section.chat)
            if store.supportsChiefTasks, isConnected {
                Text(L10n.string("mobile.chief.tab.tasks", defaultValue: "Tasks")).tag(Section.tasks)
            }
            Text(L10n.string("mobile.chief.tab.remote", defaultValue: "Remote")).tag(Section.remote)
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        // The toolbar sizes the picker to its labels; give each segment room.
        .frame(minWidth: 220, maxWidth: 300)
        .accessibilityIdentifier("ChiefSectionPicker")
    }

    /// Changes whenever the connection (or the Mac's Chief support) changes,
    /// which restarts the subscription.
    private var connectionKey: String {
        "\(store.agentChatEventSourceIdentity)|\(store.supportsChief)|\(isConnected)"
    }

    private var isConnected: Bool { store.connectionState == .connected }

    @ViewBuilder
    private var content: some View {
        if !isConnected, !model.transcript.isLoaded {
            ContentUnavailableView(
                L10n.string("mobile.chief.notConnected.title", defaultValue: "Not Connected"),
                systemImage: "bolt.horizontal.circle",
                description: Text(L10n.string(
                    "mobile.chief.notConnected.message",
                    defaultValue: "Connect to your Mac to talk to Chief."
                ))
            )
        } else if isConnected, !store.supportsChief {
            ContentUnavailableView {
                Label {
                    Text(L10n.string("mobile.chief.unsupported.title", defaultValue: "Chief Isn't Available"))
                } icon: {
                    ChiefStar().frame(width: 44, height: 44)
                }
            } description: {
                Text(L10n.string(
                    "mobile.chief.unsupported.message",
                    defaultValue: "Update Fleet on this Mac to talk to Chief from your phone."
                ))
            }
        } else if model.transcript.isLoaded {
            transcript
        } else if model.phase == .failed {
            ContentUnavailableView {
                Label(
                    L10n.string("mobile.chief.loadFailed.title", defaultValue: "Couldn't Load Chief"),
                    systemImage: "exclamationmark.bubble"
                )
            } actions: {
                Button(L10n.string("mobile.chief.loadFailed.retry", defaultValue: "Try Again")) {
                    Task { await model.refresh() }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var transcript: some View {
        let rows = model.rows
        let answering = model.answeringEntryIDs
        let choices = model.visibleChoices
        let answer = ChiefAnswerAction { [model] entryID, choice in
            Task { await model.answer(entryID: entryID, choice: choice) }
        }
        let thumbnails = model.thumbnails
        let loadThumbnail: (ChiefMobileAttachment) -> Void = { [model] attachment in
            model.loadThumbnail(attachment)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if model.transcript.hasEarlier {
                    Text(L10n.string("mobile.chief.earlierOnMac", defaultValue: "Earlier messages are on your Mac."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                if rows.isEmpty, !model.transcript.isRunning {
                    Text(L10n.string(
                        "mobile.chief.empty",
                        defaultValue: "Ask Chief to start agents, check on them, or tell you what changed."
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                }
                ForEach(rows) { entry in
                    ChiefEntryRow(
                        entry: entry,
                        isAnswering: answering.contains(entry.id),
                        answer: { choice in answer.run(entry.id, choice) },
                        thumbnails: Self.thumbnails(for: entry, in: thumbnails),
                        loadThumbnail: loadThumbnail
                    )
                }
                ChiefDraftRow(draft: model.transcript.draft, isRunning: model.transcript.isRunning)
                if let choices {
                    ChiefChoiceButtons(options: choices.options) { option in
                        Task { await model.choose(option, entryID: choices.entryID) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            // A chat reads bottom-up: the status-bar tap would jump to the
            // oldest message, so it is turned off. The tab re-tap is
            // intercepted in the tab scaffold and goes to the latest message.
            .background(ScrollsToTopDisabler())
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height - geometry.contentInsets.bottom
                >= geometry.contentSize.height - 80
        } action: { _, nearBottom in
            isNearBottom = nearBottom
        }
        // A bound scroll position takes over from `defaultScrollAnchor` once the
        // user scrolls, so new rows land below the fold: follow them here.
        .onChange(of: rows.last?.id) { _, _ in
            if followsLatest { withAnimation { scrollPosition.scrollTo(edge: .bottom) } }
        }
        .onChange(of: model.transcript.draft) { _, _ in
            if followsLatest { scrollPosition.scrollTo(edge: .bottom) }
        }
        .onChange(of: tabReselect) { _, reselect in
            store.recordAppEvent(.chiefTabReselected, count: reselect.systemScrollsToTop ? 0 : 1)
            returnsToLatestAfterRetap = true
            guard reselect.systemScrollsToTop else {
                scrollToLatestAfterRetap()
                return
            }
            // The re-tap was not intercepted and the system scrolls to the top:
            // go to the latest message once that scroll settles, or shortly
            // after if it never starts.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                scrollToLatestAfterRetap()
            }
        }
        .onScrollPhaseChange { oldPhase, phase in
            guard phase == .idle else { return }
            // Only the user's own scrolling decides whether to follow: content
            // growing under a still view must not switch following off.
            if oldPhase == .interacting || oldPhase == .decelerating {
                followsLatest = isNearBottom
            }
            scrollToLatestAfterRetap()
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        .accessibilityIdentifier("ChiefTranscript")
    }

    /// Only this row's thumbnails, so a fetched image re-renders only its own row.
    private static func thumbnails(for entry: ChiefMobileEntry, in all: [String: UIImage]) -> [String: UIImage] {
        guard let attachments = entry.attachments, !attachments.isEmpty else { return [:] }
        var found: [String: UIImage] = [:]
        for attachment in attachments {
            if let image = all[attachment.id] { found[attachment.id] = image }
        }
        return found
    }

    private func scrollToLatestAfterRetap() {
        guard returnsToLatestAfterRetap else { return }
        returnsToLatestAfterRetap = false
        followsLatest = true
        withAnimation { scrollPosition.scrollTo(edge: .bottom) }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = model.actionError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.pendingAttachments.isEmpty {
                ChiefComposerAttachmentTray(attachments: model.pendingAttachments) { id in
                    model.removeAttachment(id)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if store.supportsChiefAttachments, isConnected {
                    attachMenu
                }
                TextField(
                    L10n.string("mobile.chief.composer.placeholder", defaultValue: "Message Chief"),
                    text: $composerText,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(minHeight: Self.composerRowHeight)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .focused($composerFocused)
                .id(composerResetToken)
                .accessibilityIdentifier("ChiefComposerField")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.composerButtonSide, height: Self.composerButtonSide)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.accentColor : Color(uiColor: .tertiaryLabel))
                .frame(height: Self.composerRowHeight)
                .disabled(!canSend)
                .accessibilityLabel(L10n.string("mobile.chief.send", defaultValue: "Send"))
                .accessibilityIdentifier("ChiefSendButton")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .photosPicker(
            isPresented: $showsPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: max(1, ChiefMobileAttachmentLimits.maxPerMessage - model.pendingAttachments.count),
            matching: .images
        )
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                var images: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        images.append(image)
                    }
                }
                model.attachPhotos(images)
            }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            ChiefCameraPicker { image in model.attachPhotos([image]) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.attachFiles(urls) }
        }
    }

    private var attachMenu: some View {
        Menu {
            Button {
                showsPhotoPicker = true
            } label: {
                Label(L10n.string("mobile.chief.attachment.photos", defaultValue: "Photo Library"), systemImage: "photo.on.rectangle")
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    showsCamera = true
                } label: {
                    Label(L10n.string("mobile.chief.attachment.camera", defaultValue: "Take Photo"), systemImage: "camera")
                }
            }
            Button {
                showsFileImporter = true
            } label: {
                Label(L10n.string("mobile.chief.attachment.files", defaultValue: "Choose File"), systemImage: "folder")
            }
        } label: {
            // A clear button as large as the send button; the glyph is a smaller
            // thin paperclip centered in it.
            Image(systemName: "paperclip")
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(Color(uiColor: model.canAddAttachment ? .secondaryLabel : .tertiaryLabel))
                .frame(width: Self.composerButtonSide, height: Self.composerButtonSide)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .frame(height: Self.composerRowHeight)
        .disabled(!model.canAddAttachment)
        .accessibilityLabel(L10n.string("mobile.chief.attachment.add", defaultValue: "Add Attachment"))
        .accessibilityIdentifier("ChiefAttachButton")
    }

    /// The send button's size; the attach button is the same size.
    private static let composerButtonSide: CGFloat = 32
    /// A one-line field's height: both buttons center on its line and stay at
    /// the bottom as the field grows.
    private static let composerRowHeight: CGFloat = 44

    private var canSend: Bool {
        guard isConnected, !model.isSending, !model.isUploading else { return false }
        return !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.readyAttachments.isEmpty
    }

    /// Clears the field at once; the draft comes back only if the Mac did not get the message.
    private func send() {
        let text = composerText
        let keepsFocus = composerFocused
        composerText = ""
        composerResetToken += 1
        followsLatest = true
        if keepsFocus {
            Task { @MainActor in
                await Task.yield()
                composerFocused = true
            }
        }
        let started = Date()
        Task {
            let sent = await model.send(text)
            if sent {
                store.recordAppEvent(.chiefMessageSent, startedAt: started)
            } else {
                store.recordAppEvent(.chiefMessageSendFailed, startedAt: started)
                if composerText.isEmpty { composerText = text }
            }
        }
    }
}
#endif
