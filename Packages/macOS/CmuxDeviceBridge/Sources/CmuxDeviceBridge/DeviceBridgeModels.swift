import Foundation

/// What a device's bridge is doing, as Fleet shows it. Raw values are the CLI's
/// `--json` `state` key.
public enum DeviceBridgeState: String, Codable, Sendable, CaseIterable {
    /// No bridge.
    case off
    case starting
    /// The bridge is up; the device hasn't connected through it (asleep, locked, away from Wi‑Fi).
    case waiting
    /// The device connected; Xcode's first tunnel isn't up yet.
    case preparing
    /// Xcode and devicectl reach the device through the bridge.
    case ready
    /// Needs attention: `detail` says what.
    case error
    /// The device is on this Mac's Wi‑Fi: Xcode reaches it directly, the bridge stands aside.
    case local

    init(_ status: BridgeStatus) {
        self = DeviceBridgeState(rawValue: status.rawValue) ?? .off
    }

    /// Xcode and devicectl can reach the device now.
    public var reachable: Bool {
        self == .ready || self == .local
    }
}

/// One saved device and its bridge.
public struct DeviceBridgeDevice: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    /// Hardware UDID (xcodebuild `-destination id=`, devicectl `--device`); learned on first connect.
    public let udid: String?
    /// devicectl's deviceType: iPhone, iPad, realityDevice, appleTV.
    public let kind: String?
    /// Its mesh VPN address.
    public let address: String
    /// Its Tailscale name (or the address entered by hand).
    public let meshName: String
    public let remotePairingPort: UInt16
    public let state: DeviceBridgeState
    /// "wifi" or "cellular", while ready (or paused on cellular).
    public let network: String?
    /// Why it needs attention, or what it is doing; empty when there is nothing to say.
    public let detail: String
    /// Left on: restored at launch and retried after errors.
    public let wanted: Bool
    public let tunnelPorts: [UInt16]

    public init(id: UUID, name: String, udid: String?, kind: String?, address: String, meshName: String,
                remotePairingPort: UInt16, state: DeviceBridgeState, network: String?, detail: String,
                wanted: Bool, tunnelPorts: [UInt16])
    {
        self.id = id
        self.name = name
        self.udid = udid
        self.kind = kind
        self.address = address
        self.meshName = meshName
        self.remotePairingPort = remotePairingPort
        self.state = state
        self.network = network
        self.detail = detail
        self.wanted = wanted
        self.tunnelPorts = tunnelPorts
    }

    /// The device a handle names: its id, its name (exact, else a unique prefix, any case),
    /// or its UDID (or a unique prefix of it, 6 characters at least). With one device, an
    /// empty handle names it.
    public static func resolve(_ handle: String, in devices: [DeviceBridgeDevice])
        -> Result<DeviceBridgeDevice, DeviceBridgeError>
    {
        let needle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            switch devices.count {
            case 1: return .success(devices[0])
            case 0: return .failure(.noDevices)
            default: return .failure(.ambiguous("", devices.map(\.name)))
            }
        }
        if let uuid = UUID(uuidString: needle), let byID = devices.first(where: { $0.id == uuid }) {
            return .success(byID)
        }
        let lower = needle.lowercased()
        if let exact = devices.first(where: { $0.name.lowercased() == lower }) {
            return .success(exact)
        }
        let prefixed = devices.filter { $0.name.lowercased().hasPrefix(lower) }
        if prefixed.count == 1 {
            return .success(prefixed[0])
        }
        if prefixed.count > 1 {
            return .failure(.ambiguous(needle, prefixed.map(\.name)))
        }
        if needle.count >= 6 {
            let byUDID = devices.filter { $0.udid?.lowercased().hasPrefix(lower) == true }
            if byUDID.count == 1 {
                return .success(byUDID[0])
            }
        }
        return .failure(.notFound(needle))
    }
}

/// A paired device seen on this Mac's network, ready to be added.
public struct DeviceBridgeCandidate: Codable, Sendable, Equatable {
    /// Its Bonjour instance name: what `add` takes.
    public let instance: String
    /// Its Bonjour host name, without `.local`.
    public let host: String
    public let addresses: [String]
    public let port: UInt16
    public let udid: String?
    public let kind: String?
    /// Already saved under this name.
    public let savedAs: String?
    /// The Tailscale peer it is, when its address on this network settles it.
    public let peer: DeviceBridgePeer?
}

/// A Tailscale peer.
public struct DeviceBridgePeer: Codable, Sendable, Equatable {
    public let name: String
    public let dnsName: String
    public let address: String?
    public let os: String
    public let online: Bool
    /// Tailscale reaches it directly (not through a DERP relay).
    public let direct: Bool

    init(_ mesh: MeshDevice) {
        name = mesh.name
        dnsName = mesh.dnsName
        address = mesh.ipv4
        os = mesh.os
        online = mesh.online
        direct = !mesh.curAddr.isEmpty
    }
}

public struct DeviceBridgeDiscovery: Codable, Sendable, Equatable {
    public let candidates: [DeviceBridgeCandidate]
    public let peers: [DeviceBridgePeer]
    /// Why Tailscale couldn't be asked, if it couldn't.
    public let meshError: String?
}

public struct DeviceBridgeCheck: Codable, Sendable, Equatable {
    public enum Result: String, Codable, Sendable { case ok, warning, fail }
    /// "mac", or the device's name.
    public let scope: String
    public let result: Result
    public let message: String
    /// What to do about it; nil when it passed.
    public let fix: String?

    public init(scope: String, result: Result, message: String, fix: String?) {
        self.scope = scope
        self.result = result
        self.message = message
        self.fix = result == .ok ? nil : fix
    }
}

public struct DeviceBridgeLogLine: Sendable, Equatable {
    public let date: Date
    public let message: String
}

public enum DeviceBridgeError: Error, Equatable, Sendable {
    case noDevices
    case notFound(String)
    case ambiguous(String, [String])
    case refused(String)

    public var message: String {
        switch self {
        case .noDevices: return "No devices saved. Add one: `fleet device scan`, then `fleet device add`."
        case .notFound(let handle): return "No device named \(handle)."
        case .ambiguous(let handle, let names):
            return handle.isEmpty ? "Which device? \(names.joined(separator: ", "))"
                : "\(handle) could be \(names.joined(separator: ", "))."
        case .refused(let why): return why
        }
    }
}
