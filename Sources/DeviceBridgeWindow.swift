import AppKit
import CmuxDeviceBridge
import SwiftUI

/// The Devices window: saved devices and their bridges, adding one, the health check
/// and the activity log.
@MainActor
final class DeviceBridgeWindowController: NSObject, NSWindowDelegate {
    static let shared = DeviceBridgeWindowController()
    private var window: NSWindow?

    func show() {
        DeviceBridgeService.shared.start()
        if window == nil {
            let hosting = NSHostingController(rootView: DeviceBridgeView(hub: DeviceBridgeService.shared.hub))
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "deviceBridge.window.title", defaultValue: "Devices")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 620, height: 520))
            window.minSize = NSSize(width: 480, height: 360)
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("FleetDeviceBridgeWindow")
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

#if DEBUG
    /// The window rendered into a PNG, for dogfood checks without screen recording.
    func debugSnapshotPNG() -> Data? {
        guard let view = window?.contentView, window?.isVisible == true,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
#endif
}

/// What a device row can do, as closures: rows hold values only (no store below the list).
struct DeviceBridgeRowActions {
    var toggle: (UUID, Bool) -> Void
    var findPort: (UUID) -> Void
    var rename: (DeviceBridgeDevice) -> Void
    var remove: (DeviceBridgeDevice) -> Void
}

struct DeviceBridgeView: View {
    @ObservedObject var hub: DeviceBridgeHub
    @State private var adding = false
    @State private var checks: [DeviceBridgeCheck]?
    @State private var checking = false
    @State private var showLog = false
    @State private var renaming: DeviceBridgeDevice?
    @State private var newName = ""
    @State private var removing: DeviceBridgeDevice?
    @State private var portMessage: String?

    var body: some View {
        let devices = hub.devices
        let log = hub.log.suffix(120).map { "\($0.date.formatted(date: .omitted, time: .standard))  \($0.message)" }
        VStack(alignment: .leading, spacing: 12) {
            header
            if devices.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(devices) { device in
                            DeviceBridgeRow(device: device, actions: rowActions)
                        }
                    }
                }
            }
            if let portMessage {
                Text(portMessage).font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup(isExpanded: $showLog) {
                ScrollView {
                    Text(log.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
            } label: {
                Text(String(localized: "deviceBridge.log", defaultValue: "Activity"))
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 360, alignment: .topLeading)
        .sheet(isPresented: $adding) {
            DeviceBridgeAddSheet(hub: hub, done: { adding = false })
        }
        .sheet(isPresented: Binding(get: { checks != nil }, set: { if !$0 { checks = nil } })) {
            DeviceBridgeChecksSheet(checks: checks ?? [], done: { checks = nil })
        }
        .alert(String(localized: "deviceBridge.rename.title", defaultValue: "Rename Device"),
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(String(localized: "deviceBridge.rename.placeholder", defaultValue: "Name"), text: $newName)
            Button(String(localized: "deviceBridge.rename.confirm", defaultValue: "Rename")) {
                if let device = renaming, case .failure(let error) = hub.rename(device.id, to: newName) {
                    portMessage = error.message
                }
                renaming = nil
            }
            Button(String(localized: "deviceBridge.cancel", defaultValue: "Cancel"), role: .cancel) { renaming = nil }
        }
        .confirmationDialog(
            String(localized: "deviceBridge.remove.title", defaultValue: "Remove this device?"),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button(String(localized: "deviceBridge.remove.confirm", defaultValue: "Remove"), role: .destructive) {
                if let device = removing { hub.remove(device.id) }
                removing = nil
            }
        } message: {
            Text(String(localized: "deviceBridge.remove.message",
                        defaultValue: "Its bridge stops. Xcode's own pairing with the device stays."))
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "deviceBridge.window.title", defaultValue: "Devices"))
                    .font(.title2.weight(.semibold))
                Text(String(
                    localized: "deviceBridge.window.subtitle",
                    defaultValue: "Run and debug on your iPhone or iPad from Xcode when it is on another network, over Tailscale."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(String(localized: "deviceBridge.check", defaultValue: "Check Setup")) {
                checking = true
                Task {
                    checks = await hub.doctor()
                    checking = false
                }
            }
            .disabled(checking)
            Button(String(localized: "deviceBridge.add", defaultValue: "Add Device…")) { adding = true }
                .keyboardShortcut("n", modifiers: [.command])
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "deviceBridge.empty.title", defaultValue: "No devices yet"))
                .font(.headline)
            Text(String(
                localized: "deviceBridge.empty.body",
                defaultValue: "You need: the device paired with this Mac's Xcode once (USB, Developer Mode on), Tailscale on both and signed in to the same tailnet, and the device on this Mac's Wi‑Fi while you add it. Then press Add Device…"
            ))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rowActions: DeviceBridgeRowActions {
        DeviceBridgeRowActions(
            toggle: { id, on in on ? hub.startBridge(id) : hub.stopBridge(id) },
            findPort: { id in
                portMessage = String(localized: "deviceBridge.findPort.running", defaultValue: "Looking for its port…")
                Task { portMessage = await hub.findPort(id) }
            },
            rename: { device in
                newName = device.name
                renaming = device
            },
            remove: { removing = $0 }
        )
    }
}

struct DeviceBridgeRow: View {
    let device: DeviceBridgeDevice
    let actions: DeviceBridgeRowActions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .frame(width: 28)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.name).font(.headline)
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(DeviceBridgeService.title(device.state, network: device.network))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(addressLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if !device.detail.isEmpty {
                    Text(device.detail)
                        .font(.caption)
                        .foregroundStyle(device.state == .error ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(get: { device.wanted }, set: { actions.toggle(device.id, $0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(String(localized: "deviceBridge.toggle.help",
                             defaultValue: "Keep this device's bridge on, also after Fleet restarts"))
            Menu {
                Button(String(localized: "deviceBridge.findPort", defaultValue: "Find RemotePairing Port")) {
                    actions.findPort(device.id)
                }
                if let udid = device.udid {
                    Button(String(localized: "deviceBridge.copyUDID", defaultValue: "Copy UDID")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(udid, forType: .string)
                    }
                }
                Button(String(localized: "deviceBridge.rename", defaultValue: "Rename…")) { actions.rename(device) }
                Divider()
                Button(String(localized: "deviceBridge.remove", defaultValue: "Remove…"), role: .destructive) {
                    actions.remove(device)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var addressLine: String {
        var parts = [device.meshName.isEmpty ? device.address : "\(device.meshName) (\(device.address))"]
        if let udid = device.udid { parts.append(udid) }
        return parts.joined(separator: " · ")
    }

    private var symbol: String {
        switch device.kind {
        case "iPad": return "ipad"
        case "appleTV": return "appletv"
        case "realityDevice": return "vision.pro"
        default: return "iphone"
        }
    }

    private var color: Color {
        switch device.state {
        case .ready, .local: return .green
        case .waiting, .starting, .preparing: return .yellow
        case .error: return .orange
        case .off: return .gray
        }
    }
}

/// Finds paired devices on this Mac's network and saves one with its Tailscale peer.
struct DeviceBridgeAddSheet: View {
    let hub: DeviceBridgeHub
    let done: () -> Void
    @State private var discovery: DeviceBridgeDiscovery?
    @State private var scanning = false
    @State private var picked: String?
    @State private var peer = ""
    @State private var manualAddress = ""
    @State private var name = ""
    /// What the sheet filled in itself: those follow the picked device until the user edits them.
    @State private var autoName = ""
    @State private var autoPeer = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "deviceBridge.add.title", defaultValue: "Add Device"))
                .font(.title3.weight(.semibold))
            Text(String(
                localized: "deviceBridge.add.body",
                defaultValue: "Keep the device unlocked on this Mac's Wi‑Fi. Fleet looks for paired devices announcing themselves here."
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if scanning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "deviceBridge.add.scanning", defaultValue: "Looking for devices…"))
                }
            } else if let discovery {
                found(discovery)
            }
            if let error {
                Text(error).foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Button(String(localized: "deviceBridge.add.rescan", defaultValue: "Scan Again")) { scan() }
                    .disabled(scanning)
                Spacer()
                Button(String(localized: "deviceBridge.cancel", defaultValue: "Cancel"), role: .cancel) { done() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "deviceBridge.add.confirm", defaultValue: "Add and Start")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked == nil || saving || (peer.isEmpty && manualAddress.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 540, height: 460)
        .onAppear { scan() }
    }

    @ViewBuilder
    private func found(_ discovery: DeviceBridgeDiscovery) -> some View {
        let open = discovery.candidates.filter { $0.savedAs == nil }
        if open.isEmpty {
            Text(String(
                localized: "deviceBridge.add.none",
                defaultValue: "No unsaved paired device answered. Check it is unlocked on this Wi‑Fi and paired with this Mac's Xcode, then scan again."
            ))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Picker(String(localized: "deviceBridge.add.device", defaultValue: "Device"), selection: $picked) {
                ForEach(open, id: \.instance) { candidate in
                    Text(candidate.host + (candidate.kind.map { " (\($0))" } ?? "")).tag(Optional(candidate.instance))
                }
            }
            .onChange(of: picked) { _ in follow(discovery) }
            if let meshError = discovery.meshError {
                Text(meshError).foregroundStyle(.orange).font(.callout)
            }
            Picker(String(localized: "deviceBridge.add.peer", defaultValue: "On Tailscale"), selection: $peer) {
                Text(String(localized: "deviceBridge.add.peer.none", defaultValue: "Choose…")).tag("")
                ForEach(discovery.peers, id: \.name) { peer in
                    Text(peer.name + (peer.address.map { " (\($0))" } ?? "")
                        + (peer.online ? "" : " — " + String(localized: "deviceBridge.add.offline", defaultValue: "offline")))
                        .tag(peer.name)
                }
            }
            TextField(String(localized: "deviceBridge.add.manual", defaultValue: "Or its address on another mesh VPN"),
                      text: $manualAddress)
            HStack {
                Text(String(localized: "deviceBridge.add.name", defaultValue: "Name"))
                TextField(String(localized: "deviceBridge.add.name", defaultValue: "Name"), text: $name)
            }
        }
    }

    private func follow(_ discovery: DeviceBridgeDiscovery) {
        guard let candidate = discovery.candidates.first(where: { $0.instance == picked }) else { return }
        if peer.isEmpty || peer == autoPeer {
            autoPeer = candidate.peer?.name ?? ""
            peer = autoPeer
        }
        if name.isEmpty || name == autoName {
            autoName = candidate.host
            name = autoName
        }
    }

    private func scan() {
        scanning = true
        error = nil
        Task {
            let found = await hub.discover(seconds: 4)
            discovery = found
            scanning = false
            if picked == nil || !found.candidates.contains(where: { $0.instance == picked }) {
                picked = found.candidates.first { $0.savedAs == nil }?.instance
            }
            follow(found)
        }
    }

    private func save() {
        guard let picked else { return }
        saving = true
        Task {
            let result = await hub.add(instance: picked, peer: manualAddress.isEmpty ? peer : nil,
                                       address: manualAddress.isEmpty ? nil : manualAddress, name: name)
            saving = false
            switch result {
            case .success: done()
            case .failure(let failure): error = failure.message
            }
        }
    }
}

struct DeviceBridgeChecksSheet: View {
    let checks: [DeviceBridgeCheck]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "deviceBridge.check.title", defaultValue: "Setup Check"))
                .font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: check.result == .ok ? "checkmark.circle.fill"
                                : check.result == .warning ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(check.result == .ok ? Color.green : check.result == .warning ? .yellow : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(check.scope == "mac" ? check.message : "\(check.scope): \(check.message)")
                                    .fixedSize(horizontal: false, vertical: true)
                                if let fix = check.fix {
                                    Text(fix).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(String(localized: "deviceBridge.done", defaultValue: "Done")) { done() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 440)
    }
}
