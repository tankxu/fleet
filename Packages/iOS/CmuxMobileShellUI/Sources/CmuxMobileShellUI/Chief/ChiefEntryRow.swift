#if os(iOS)
import CMUXMobileCore
import CmuxMobileSupport
import SwiftUI
import UIKit

/// One row of Chief's chat on the phone.
///
/// Rendered below the transcript's `LazyVStack`, so it takes only a value
/// snapshot and closures, never the model or the shell store.
struct ChiefEntryRow: View {
    let entry: ChiefMobileEntry
    /// Whether an answer to this approval card is in flight.
    let isAnswering: Bool
    /// Answers this approval card with one of its options.
    let answer: (String) -> Void
    /// Thumbnails of this row's image attachments fetched so far, by id.
    var thumbnails: [String: UIImage] = [:]
    /// Asks for an image attachment's thumbnail.
    var loadThumbnail: (ChiefMobileAttachment) -> Void = { _ in }

    var body: some View {
        switch entry.knownKind {
        case .user:
            userBubble
        case .chief:
            ChiefReplyText(text: ChiefMobileChoices(text: entry.text).body, choice: entry.choice)
        case .tool:
            toolRow
        case .approval:
            approvalCard
        case .event:
            eventRow
        case .report:
            reportRow
        case .memory:
            memoryRow
        case .error:
            Label(entry.text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        case nil:
            Text(entry.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .foregroundStyle(.white)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                if let attachments = entry.attachments, !attachments.isEmpty {
                    ChiefSentAttachmentsView(attachments: attachments, thumbnails: thumbnails,
                                             loadThumbnail: loadThumbnail)
                }
            }
        }
        .accessibilityIdentifier("ChiefUserMessage")
    }

    private var toolRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            toolStatusIcon
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .font(.footnote.monospaced())
                    .lineLimit(2)
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var toolStatusIcon: some View {
        switch entry.status {
        case "running":
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel(L10n.string("mobile.chief.tool.running", defaultValue: "Running"))
        case "failed":
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel(L10n.string("mobile.chief.tool.failed", defaultValue: "Failed"))
        default:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel(L10n.string("mobile.chief.tool.done", defaultValue: "Done"))
        }
    }

    private var approvalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                L10n.string("mobile.chief.approval.title", defaultValue: "Chief wants to run"),
                systemImage: "hand.raised"
            )
            .font(.subheadline.weight(.semibold))
            Text(entry.text)
                .font(.footnote.monospaced())
                .lineLimit(8)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            if entry.isPendingApproval {
                approvalButtons
            } else {
                Text(approvalStatusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("ChiefApprovalCard")
    }

    private var approvalButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(L10n.string("mobile.chief.approval.allow", defaultValue: "Allow")) { answer("Allow") }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("ChiefApprovalAllow")
                Button(L10n.string("mobile.chief.approval.deny", defaultValue: "Deny")) { answer("Deny") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("ChiefApprovalDeny")
                if isAnswering {
                    ProgressView().controlSize(.small)
                }
            }
            if let always = entry.alwaysAllowOption, let rule = entry.alwaysAllowRule {
                Button(String(
                    format: L10n.string("mobile.chief.approval.always", defaultValue: "Always Allow “%@”"),
                    rule
                )) { answer(always) }
                .buttonStyle(.bordered)
                .lineLimit(1)
            }
        }
        .disabled(isAnswering)
    }

    private var approvalStatusText: String {
        switch entry.status {
        case "allowed": L10n.string("mobile.chief.approval.allowed", defaultValue: "Allowed")
        case "denied": L10n.string("mobile.chief.approval.denied", defaultValue: "Denied")
        default: L10n.string("mobile.chief.approval.expired", defaultValue: "Not answered")
        }
    }

    private var eventRow: some View {
        let needsInput = entry.status == "needs-input"
        let tint: Color = needsInput ? .orange : .green
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: needsInput ? "hand.raised.fill" : "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.detail ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(needsInput
                        ? L10n.string("mobile.chief.event.needsInput", defaultValue: "Needs input")
                        : L10n.string("mobile.chief.event.finished", defaultValue: "Finished"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reportRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                String(
                    format: L10n.string("mobile.chief.report.from", defaultValue: "Report from %@"),
                    entry.detail ?? ""
                ),
                systemImage: "tray.and.arrow.down"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Text(entry.text)
                .font(.footnote)
                .lineLimit(6)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var memoryRow: some View {
        Label {
            Text(entry.text)
                .strikethrough(entry.status == "forgotten")
        } icon: {
            Image(systemName: "brain")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityHint(L10n.string("mobile.chief.memory.saved", defaultValue: "Chief remembered this"))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
