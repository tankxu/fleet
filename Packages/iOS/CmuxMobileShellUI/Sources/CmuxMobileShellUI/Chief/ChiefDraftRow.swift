#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
import SwiftUI

/// The reply Chief is writing right now, or a working indicator while a turn
/// runs without text yet.
struct ChiefDraftRow: View {
    let draft: String
    let isRunning: Bool

    var body: some View {
        let visible = ChiefMobileChoices(text: draft).body
        if !visible.isEmpty {
            ChiefReplyText(text: visible)
                .opacity(0.85)
        } else if isRunning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("mobile.chief.working", defaultValue: "Working…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("ChiefWorkingIndicator")
        }
    }
}
#endif
