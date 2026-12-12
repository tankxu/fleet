import AppKit
import CmuxDeviceBridge
import Foundation
import UserNotifications

/// Fleet's device bridge: Xcode and devicectl reach a paired iPhone or iPad on another
/// network over Tailscale, while Fleet runs. One hub for the app; the Devices window,
/// `fleet device …` and Chief all go through it.
@MainActor
final class DeviceBridgeService {
    static let shared = DeviceBridgeService()

    let hub: DeviceBridgeHub
    private var started = false
    /// The last error said for each device, so a retry failing the same way isn't said again.
    private var saidErrors: [UUID: String] = [:]

    private init() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.cmuxterm.app"
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        DeviceBridgeHub.configure(
            identifier: bundleID + ".devices",
            directory: support.appendingPathComponent(bundleID, isDirectory: true)
                .appendingPathComponent("DeviceBridge", isDirectory: true)
        )
        hub = DeviceBridgeHub()
        hub.onLog = { message in
#if DEBUG
            cmuxDebugLog("device.bridge \(message)")
#else
            _ = message
#endif
        }
        hub.onStateChange = { [weak self] device, old in
            self?.stateChanged(device, from: old)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        hub.start()
    }

    func shutdown() {
        guard started else { return }
        hub.shutdown()
    }

    /// Ready and needs-attention are worth a line in Chief; a new error is worth a notification.
    private func stateChanged(_ device: DeviceBridgeDevice, from old: DeviceBridgeState) {
        switch device.state {
        case .ready:
            saidErrors[device.id] = nil
            ChiefService.shared.deviceBridgeChanged(name: device.name, state: device.state.rawValue, detail: "")
        case .local:
            saidErrors[device.id] = nil
        case .error:
            guard saidErrors[device.id] != device.detail else { return }
            saidErrors[device.id] = device.detail
            ChiefService.shared.deviceBridgeChanged(name: device.name, state: device.state.rawValue, detail: device.detail)
            let content = UNMutableNotificationContent()
            content.title = String(
                localized: "deviceBridge.notification.error.title",
                defaultValue: "\(device.name) needs attention"
            )
            content.subtitle = String(localized: "deviceBridge.notification.subtitle", defaultValue: "Device bridge")
            content.body = device.detail
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "device-bridge.\(device.id.uuidString)", content: content, trigger: nil)
            )
        case .off, .starting, .waiting, .preparing:
            break
        }
    }

    /// The state as the Devices window and the CLI's plain output say it.
    static func title(_ state: DeviceBridgeState, network: String?) -> String {
        let base: String
        switch state {
        case .off: base = String(localized: "deviceBridge.state.off", defaultValue: "Off")
        case .starting: base = String(localized: "deviceBridge.state.starting", defaultValue: "Starting…")
        case .waiting: base = String(localized: "deviceBridge.state.waiting", defaultValue: "Waiting for device")
        case .preparing: base = String(localized: "deviceBridge.state.preparing", defaultValue: "Connecting…")
        case .ready: base = String(localized: "deviceBridge.state.ready", defaultValue: "Ready for Xcode")
        case .error: base = String(localized: "deviceBridge.state.error", defaultValue: "Needs attention")
        case .local: base = String(localized: "deviceBridge.state.local", defaultValue: "On this Wi‑Fi")
        }
        switch network {
        case "wifi": return base + " · " + String(localized: "deviceBridge.network.wifi", defaultValue: "Wi‑Fi")
        case "cellular": return base + " · " + String(localized: "deviceBridge.network.cellular", defaultValue: "Cellular")
        default: return base
        }
    }
}
