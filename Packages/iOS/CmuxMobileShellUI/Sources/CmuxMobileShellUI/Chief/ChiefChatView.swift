#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
import SwiftUI

/// The Chief tab: Fleet's chat agent on the connected Mac, readable and
/// writable from the phone.
///
/// Shows the same conversation as the Chief window on the Mac, live, and lets
/// the user send messages, answer approval cards, tap a reply's choice
/// buttons and stop a running turn.
struct ChiefChatView: View {
    let store: CMUXMobileShellStore

    @State private var model = ChiefChatModel()
    @State private var composerText = ""
    /// Starts at the latest message; a Chief tab re-tap returns here.
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chiefTabReselectCount) private var tabReselectCount

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(L10n.string("mobile.chief.title", defaultValue: "Chief"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if model.transcript.isRunning {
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
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.refresh() }
        }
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
        let rows = model.transcript.entries
        let answering = model.answeringEntryIDs
        let choices = model.visibleChoices
        let answer = ChiefAnswerAction { [model] entryID, choice in
            Task { await model.answer(entryID: entryID, choice: choice) }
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
                        answer: { choice in answer.run(entry.id, choice) }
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
            // A chat reads bottom-up: the system's tab re-tap and status-bar
            // tap would jump to the oldest message, so they are turned off and
            // a re-tap goes to the latest message instead.
            .background(ScrollsToTopDisabler())
        }
        .scrollPosition($scrollPosition)
        .onChange(of: tabReselectCount) { _, _ in
            store.recordAppEvent(.chiefTabReselected)
            Task { @MainActor in
                // After the tap's own handling, so nothing scrolls after this.
                await Task.yield()
                withAnimation { scrollPosition.scrollTo(edge: .bottom) }
            }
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

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = model.actionError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    L10n.string("mobile.chief.composer.placeholder", defaultValue: "Message Chief"),
                    text: $composerText,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityIdentifier("ChiefComposerField")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                }
                .disabled(!canSend)
                .accessibilityLabel(L10n.string("mobile.chief.send", defaultValue: "Send"))
                .accessibilityIdentifier("ChiefSendButton")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool {
        isConnected && !model.isSending
            && !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        let text = composerText
        composerText = ""
        Task {
            let sent = await model.send(text)
            if !sent, composerText.isEmpty { composerText = text }
        }
    }
}
#endif
