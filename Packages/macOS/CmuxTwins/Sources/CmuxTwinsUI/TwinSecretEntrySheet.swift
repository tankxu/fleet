import CmuxTwins
import SwiftUI

/// Enter a secret in a secure field. The typed value is handed over once as a
/// ``TwinSecret`` and the field's state is cleared immediately; it is never
/// shown, copied, or logged.
struct TwinSecretEntrySheet: View {
    let title: String
    let path: String
    let save: (TwinSecret) -> Void
    @State private var value = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(TwinStyle.title)
            Text(path).font(TwinStyle.mono).foregroundStyle(.secondary).lineLimit(2)
            SecureField(String(localized: "twins.secretEntry.placeholder", defaultValue: "Paste the secret", bundle: .module), text: $value)
                .textFieldStyle(.roundedBorder)
                .privacySensitive()
                .onSubmit(commit)
            Text(String(localized: "twins.secretEntry.hint", defaultValue: "Written with mode 600 via secret.mjs (stdin). Fleet does not keep or display it.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(String(localized: "twins.common.cancel", defaultValue: "Cancel", bundle: .module)) { value = ""; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "twins.common.save", defaultValue: "Save", bundle: .module), action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onDisappear { value = "" }
    }

    private func commit() {
        let secret = TwinSecret(value)
        value = ""
        guard !secret.isBlank else { return }
        save(secret)
        dismiss()
    }
}
