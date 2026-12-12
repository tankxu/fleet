#if os(iOS)
import SwiftUI

/// A Chief reply's choice buttons; tapping one sends its title as the
/// user's next message.
struct ChiefChoiceButtons: View {
    let options: [String]
    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button(option) { choose(option) }
                    .buttonStyle(.bordered)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ChiefChoiceButtons")
    }
}
#endif
