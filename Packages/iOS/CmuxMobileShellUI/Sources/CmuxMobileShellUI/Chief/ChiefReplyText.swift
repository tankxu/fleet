#if os(iOS)
import CmuxMobileSupport
import SwiftUI

/// Chief's reply text with inline Markdown, plus the option the user picked
/// from its choice buttons when the Mac recorded one.
struct ChiefReplyText: View {
    let text: String
    var choice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !text.isEmpty {
                Text(Self.attributed(text))
                    .textSelection(.enabled)
            }
            if let choice {
                Label(choice, systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ChiefReply")
    }

    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
#endif
