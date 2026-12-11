import Foundation

/// Where the engine keeps its things and how it names itself. The engine came from
/// RoamRun, where this was the app's bundle id; here the host app sets it once, before
/// the first bridge, with `DeviceBridgeHub.configure`.
enum AppID {
    /// Log subsystem, notification prefix and the defaults suite.
    nonisolated(unsafe) static var bundle = "com.tankxu.fleet.devices"
    /// Saved devices and the bridge status file.
    nonisolated(unsafe) static var directory: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FleetDevices", isDirectory: true)
    /// The executable that may own a bridge (status file entries of any other are stale).
    nonisolated(unsafe) static var ownerExecutable: String = Bundle.main.executableURL?
        .resolvingSymlinksInPath().path ?? ""
    /// The host part after the stand-in records' own label; also how leftover
    /// `dns-sd -P` helpers are recognized as ours.
    static let spoofDomain = "fleetbridge.local"

    static var settings: UserDefaults? {
        UserDefaults(suiteName: bundle)
    }
}

/// Device names are how the CLI and Chief address devices.
enum DeviceName {
    /// Why a (trimmed) name can't be used, or nil.
    static func problem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Give the device a name." }
        if trimmed.count > 60 { return "Keep the name under 60 characters." }
        if trimmed.hasPrefix("-") { return "A name can't start with “-”: commands would take it for an option." }
        if trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return "A name can't contain control characters."
        }
        return nil
    }
}
