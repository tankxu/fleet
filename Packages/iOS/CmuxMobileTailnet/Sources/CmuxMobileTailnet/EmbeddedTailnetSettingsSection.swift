import Darwin
public import SwiftUI

/// Settings rows for ``EmbeddedTailnet``: the switch, the login link, the
/// node's addresses and the timings the prototype measures.
public struct EmbeddedTailnetSettingsSection: View {
    @Bindable var tailnet: EmbeddedTailnet

    public init(tailnet: EmbeddedTailnet) {
        self.tailnet = tailnet
    }

    public var body: some View {
        Section {
            Toggle(String(localized: "mobile.settings.embeddedTailnet.toggle",
                          defaultValue: "Built-in Tailscale"),
                   isOn: $tailnet.isEnabled)
                .accessibilityIdentifier("MobileSettingsEmbeddedTailnet")
            if tailnet.isEnabled {
                status
                if case let .needsLogin(url) = tailnet.phase {
                    Link(String(localized: "mobile.settings.embeddedTailnet.login",
                                defaultValue: "Log in to Tailscale…"), destination: url)
                }
                ForEach(tailnet.addresses, id: \.self) { address in
                    LabeledContent(String(localized: "mobile.settings.embeddedTailnet.address",
                                          defaultValue: "Address"), value: address)
                }
                if let dnsName = tailnet.dnsName {
                    LabeledContent(String(localized: "mobile.settings.embeddedTailnet.name",
                                          defaultValue: "Name"), value: dnsName)
                }
                if let joinDuration = tailnet.joinDuration {
                    LabeledContent(String(localized: "mobile.settings.embeddedTailnet.joinTime",
                                          defaultValue: "Connected after"),
                                   value: joinDuration.formatted(.units(allowed: [.seconds, .milliseconds])))
                }
                if let duration = tailnet.lastForegroundDialDuration {
                    LabeledContent(String(localized: "mobile.settings.embeddedTailnet.resumeTime",
                                          defaultValue: "Reconnect after foreground"),
                                   value: duration.formatted(.units(allowed: [.seconds, .milliseconds])))
                }
                if let lastDial = tailnet.lastDial {
                    LabeledContent(String(localized: "mobile.settings.embeddedTailnet.lastDial",
                                          defaultValue: "Last connection"), value: lastDial)
                }
                LabeledContent(String(localized: "mobile.settings.embeddedTailnet.memory",
                                      defaultValue: "App memory"),
                               value: Self.footprint())
            }
        } header: {
            Text(String(localized: "mobile.settings.embeddedTailnet.header",
                        defaultValue: "Tailscale (experimental)"))
        } footer: {
            Text(String(localized: "mobile.settings.embeddedTailnet.footer",
                        defaultValue: "Fleet joins your tailnet by itself, without the Tailscale VPN, and reaches your Mac's Tailscale address through it. Other apps are not affected."))
        }
    }

    @ViewBuilder private var status: some View {
        let text: String = switch tailnet.phase {
        case .off: String(localized: "mobile.settings.embeddedTailnet.off", defaultValue: "Off")
        case .starting: String(localized: "mobile.settings.embeddedTailnet.starting", defaultValue: "Connecting…")
        case .needsLogin: String(localized: "mobile.settings.embeddedTailnet.needsLogin", defaultValue: "Waiting for login")
        case .running: String(localized: "mobile.settings.embeddedTailnet.running", defaultValue: "Connected")
        case let .failed(reason): reason
        }
        LabeledContent(String(localized: "mobile.settings.embeddedTailnet.status", defaultValue: "Status"), value: text)
    }

    /// The app's physical memory footprint, as Xcode's memory gauge shows it.
    private static func footprint() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(info.phys_footprint), countStyle: .memory)
    }
}
