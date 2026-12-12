import CmuxDeviceBridge
import Foundation

/// The `device.*` socket methods behind `fleet device …`.
///
/// Reading and switching bridges runs on the main actor (`v2DeviceMainActor`).
/// `device.scan`, `device.add`, `device.doctor` and `device.find_port` wait on the
/// network for seconds, so they run on the socket worker and hop to the hub.
extension TerminalController {
    func v2DeviceMainActor(method: String, params: [String: Any]) -> V2CallResult {
        let hub = DeviceBridgeService.shared.hub
        switch method {
        case "device.list":
            return .ok(["devices": hub.devices.map(Self.deviceDict)])

        case "device.open":
            DeviceBridgeWindowController.shared.show()
            return .ok(["open": true])

        case "device.resolve":
            return v2DeviceResolved(params) { .ok(Self.deviceDict($0)) }

        case "device.up":
            return v2DeviceResolved(params) { device in
                hub.startBridge(device.id)
                return .ok(Self.deviceDict(hub.device(device.id) ?? device))
            }

        case "device.down":
            return v2DeviceResolved(params) { device in
                hub.stopBridge(device.id)
                return .ok(Self.deviceDict(hub.device(device.id) ?? device))
            }

        case "device.reconnect":
            hub.reconnectAll()
            return .ok(["devices": hub.devices.map(Self.deviceDict)])

        case "device.remove":
            return v2DeviceResolved(params) { device in
                hub.remove(device.id)
                return .ok(["removed": device.name])
            }

        case "device.rename":
            guard let name = v2RawString(params, "name") else {
                return .err(code: "invalid_params", message: "name is required", data: nil)
            }
            return v2DeviceResolved(params) { device in
                switch hub.rename(device.id, to: name) {
                case .success(let renamed): return .ok(Self.deviceDict(renamed))
                case .failure(let error): return .err(code: "refused", message: error.message, data: nil)
                }
            }

        case "device.log":
            let limit = max(1, min(v2Int(params, "limit") ?? 80, 400))
            let formatter = ISO8601DateFormatter()
            return .ok(["lines": hub.log.suffix(limit).map { "\(formatter.string(from: $0.date)) \($0.message)" }])

#if DEBUG
        case "device.debug.snapshot":
            guard let path = v2RawString(params, "path"),
                  let data = DeviceBridgeWindowController.shared.debugSnapshotPNG() else {
                return .err(code: "unavailable", message: "Devices window is not open", data: nil)
            }
            do {
                try data.write(to: URL(fileURLWithPath: path))
                return .ok(["path": path])
            } catch {
                return .err(code: "io_error", message: String(describing: error), data: nil)
            }
#endif

        default:
            return .err(code: "method_not_found", message: "Unknown method", data: nil)
        }
    }

    /// The worker-lane methods; each awaits the hub on the main actor.
    func v2DeviceWorker(method: String, params: [String: Any]) async -> V2CallResult {
        switch method {
        case "device.scan":
            let seconds = min(max((params["seconds"] as? Double) ?? Double(params["seconds"] as? Int ?? 4), 2), 20)
            let found = await DeviceBridgeService.shared.hub.discover(seconds: seconds)
            return .ok(Self.jsonObject(found) ?? [:])

        case "device.add":
            guard let instance = params["instance"] as? String, !instance.isEmpty else {
                return .err(code: "invalid_params", message: "instance is required (from `fleet device scan`)", data: nil)
            }
            let result = await DeviceBridgeService.shared.hub.add(
                instance: instance,
                peer: params["tailscale"] as? String,
                address: params["address"] as? String,
                name: params["name"] as? String,
                start: (params["start"] as? Bool) ?? true
            )
            switch result {
            case .success(let device): return .ok(Self.deviceDict(device))
            case .failure(let error): return .err(code: "refused", message: error.message, data: nil)
            }

        case "device.doctor":
            let checks = await DeviceBridgeService.shared.hub.doctor()
            return .ok([
                "healthy": !checks.contains { $0.result == .fail },
                "checks": checks.map { check -> [String: Any] in
                    var row: [String: Any] = ["scope": check.scope, "result": check.result.rawValue, "message": check.message]
                    if let fix = check.fix { row["fix"] = fix }
                    return row
                },
            ])

        case "device.find_port":
            let handle = params["device"] as? String ?? ""
            let resolved = await MainActor.run { DeviceBridgeService.shared.hub.resolve(handle) }
            switch resolved {
            case .success(let device):
                let said = await DeviceBridgeService.shared.hub.findPort(device.id)
                return .ok(["device": device.name, "result": said])
            case .failure(let error):
                return .err(code: "not_found", message: error.message, data: nil)
            }

        default:
            return .err(code: "method_not_found", message: "Unknown method", data: nil)
        }
    }

    private func v2DeviceResolved(_ params: [String: Any], _ body: (DeviceBridgeDevice) -> V2CallResult) -> V2CallResult {
        switch DeviceBridgeService.shared.hub.resolve(v2RawString(params, "device") ?? "") {
        case .success(let device): return body(device)
        case .failure(let error):
            var data: Any?
            if case .ambiguous(_, let names) = error { data = ["candidates": names] }
            return .err(code: "not_found", message: error.message, data: data)
        }
    }

    static func deviceDict(_ device: DeviceBridgeDevice) -> [String: Any] {
        var dict = (jsonObject(device) as? [String: Any]) ?? [:]
        dict["state_title"] = DeviceBridgeService.title(device.state, network: device.network)
        dict["reachable"] = device.state.reachable
        return dict
    }

    private static func jsonObject(_ value: some Encodable) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
