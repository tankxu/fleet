import AppKit
import CmuxTwins
import SwiftUI

/// The one time a token's plaintext is visible: shown with a Copy button.
///
/// The copy is marked concealed/transient for clipboard managers and cleared
/// from the clipboard after 60 seconds if nothing else was copied since.
struct TwinIssuedTokenSheet: View {
    let name: String
    let identity: String
    let token: TwinSecret
    let done: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "twins.issued.title", defaultValue: "New API token", bundle: .module)).font(TwinStyle.title)
            TwinKeyValue(key: String(localized: "twins.issued.name", defaultValue: "Name", bundle: .module), value: name, mono: true)
            TwinKeyValue(key: String(localized: "twins.issued.identity", defaultValue: "Identity", bundle: .module), value: identity, mono: true)
            Text(token.reveal())
                .font(.system(size: 12, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .privacySensitive()
            Text(String(localized: "twins.issued.once", defaultValue: "This is the only time the token is shown. Only its hash is stored.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(TwinStyle.warn)
            Text(String(localized: "twins.issued.clipboard", defaultValue: "Copying marks the item concealed and clears it after 60 s, but Universal Clipboard may still sync it to your other devices.", bundle: .module))
                .font(TwinStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    TwinClipboard.copyConcealed(token)
                    copied = true
                } label: {
                    Label(copied
                          ? String(localized: "twins.issued.copied", defaultValue: "Copied", bundle: .module)
                          : String(localized: "twins.issued.copy", defaultValue: "Copy", bundle: .module),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Spacer()
                Button(String(localized: "twins.issued.done", defaultValue: "I Saved It", bundle: .module), action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}

/// Copies a token for the one-time display only.
@MainActor
struct TwinClipboard {
    static func copyConcealed(_ secret: TwinSecret) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(secret.reveal(), forType: .string)
        // nspasteboard.org markers: clipboard managers skip these items.
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        let count = pasteboard.changeCount
        // A genuine deadline: wipe our copy after 60 s unless something else was copied since.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if pasteboard.changeCount == count { pasteboard.clearContents() }
        }
    }
}
