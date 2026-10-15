import AppKit
import CMUXMobileCore
import SwiftUI

extension MobilePairingView {
    @ViewBuilder
    func connectedContent(_ ready: MobilePairingModel.Ready) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .cmuxFont(size: 36)
                .foregroundStyle(.green)
            Text(String(localized: "mobile.pairing.connected.title", defaultValue: "iPhone connected"))
                .cmuxFont(.title3, weight: .semibold)
            Text(String(localized: "mobile.pairing.connected.subtitle", defaultValue: "Your terminal workspaces are now syncing to your iPhone. You can close this window."))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // The displayed code was single-use; mint a fresh one for the next device.
            Button(String(localized: "mobile.pairing.pairAnother", defaultValue: "Pair Another Device")) {
                Task { await model.refresh() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, String(localized: "mobile.pairing.step.install", defaultValue: "Install fleet on your iPhone and open it."))
            HStack(spacing: 4) {
                Spacer(minLength: 30)
                Text(String(localized: "mobile.pairing.getApp.prompt", defaultValue: "Don't have it yet?"))
                    .cmuxFont(.caption)
                    .foregroundStyle(.secondary)
                Link(
                    String(localized: "mobile.pairing.getApp.link", defaultValue: "Get Fleet for iPhone"),
                    destination: Self.iphoneAppURL
                )
                .cmuxFont(.caption)
                Spacer(minLength: 0)
            }
            step(2, String(
                localized: "mobile.pairing.step.scan",
                defaultValue: "On your iPhone, tap Scan QR Code, then scan the code above."
            ))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .cmuxFont(.caption, weight: .bold)
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(cmuxAccentColor(), in: Circle())
            Text(text).cmuxFont(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    func manualFallback(_ ready: MobilePairingModel.Ready) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "mobile.pairing.manual.title", defaultValue: "Can't scan? Add this Mac manually:"))
                .cmuxFont(.caption, weight: .semibold)
                .foregroundStyle(.secondary)
            ForEach(ready.tailscaleLines, id: \.self) { line in
                Text(line).cmuxFont(.caption, design: .monospaced)
                    .textSelection(.enabled).foregroundStyle(.secondary)
            }
            if !ready.localNetworkLines.isEmpty {
                Text(String(
                    localized: "mobile.pairing.manual.localNetwork",
                    defaultValue: "Devices without Tailscale (LAN or WireGuard) can use:"
                ))
                .cmuxFont(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                ForEach(ready.localNetworkLines, id: \.self) { line in
                    Text(line).cmuxFont(.caption, design: .monospaced)
                        .textSelection(.enabled).foregroundStyle(.secondary)
                }
            }
            if let entry = ready.manualEntry {
                HStack(spacing: 8) {
                    copyButton(label: String(localized: "mobile.pairing.manual.copyIP", defaultValue: "Copy IP"), value: entry.host)
                    copyButton(label: String(localized: "mobile.pairing.manual.copyPort", defaultValue: "Copy Port"), value: String(entry.port))
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    func copyButton(label: String, value: String) -> some View {
        Button {
            guard GhosttyApp.terminalPasteboard.writeString(
                value,
                to: .general
            ) else { return }
            flashCopied(value)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copiedValue == value ? "checkmark" : "doc.on.doc")
                Text(copiedValue == value
                    ? String(localized: "mobile.pairing.manual.copied", defaultValue: "Copied")
                    : label)
            }
            .cmuxFont(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    func flashCopied(_ value: String) {
        copiedValueGeneration &+= 1
        let generation = copiedValueGeneration
        copiedValue = value
        Task { @MainActor in
            try? await ContinuousClock().sleep(for: .seconds(1.6))
            guard copiedValueGeneration == generation else { return }
            copiedValue = nil
        }
    }

    func centered<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) { content() }
            .frame(maxWidth: .infinity, minHeight: 200)
    }
}
