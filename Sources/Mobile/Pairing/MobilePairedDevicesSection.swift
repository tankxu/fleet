import CmuxFoundation
import SwiftUI

/// The pairing window's list of paired devices, each with an Unpair button.
struct MobilePairedDevicesSection: View {
    @State private var model = MobilePairedDevicesModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "mobile.pairing.devices.title", defaultValue: "Paired Devices"))
                .cmuxFont(.callout, weight: .medium)
            if model.devices.isEmpty {
                Text(String(
                    localized: "mobile.pairing.devices.empty",
                    defaultValue: "No devices are paired with this Mac yet."
                ))
                .cmuxFont(.caption)
                .foregroundStyle(.secondary)
            } else {
                ForEach(model.devices) { device in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).cmuxFont(.callout)
                            Text(String(
                                localized: "mobile.pairing.devices.pairedOn",
                                defaultValue: "Paired \(device.createdAt.formatted(date: .abbreviated, time: .shortened))"
                            ))
                            .cmuxFont(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(String(localized: "mobile.pairing.devices.unpair", defaultValue: "Unpair"), role: .destructive) {
                            model.revoke(device)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { model.start() }
        .onDisappear { model.stop() }
    }
}
