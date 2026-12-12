import Foundation

/// Bridge status shared between the menu bar app and the CLI, so either one
/// can report on — and refuse to collide with — a bridge the other runs.
// ponytail: whole-file rewrite, last writer wins; fine for a handful of devices.
enum StatusFile {
    struct Entry: Codable, Equatable {
        var pid: Int32
        /// Written by `roamrun up` (vs. the app) — decides how to stop it.
        var cli: Bool?
        var udid: String?
        var status: String
        var detail: String
        var ready: Bool
        var tunnelPorts: [UInt16]
        var updated: Date
        /// BridgeStatus raw value ("local", …): the stable key. `status` stays the display
        /// title for older RoamRun versions, which ignore this field.
        var state: String? = nil
        /// When the owner's process started, so a reused PID can't pass for it. Written from 0.1.13.
        var started: Double? = nil
        /// DeviceNetwork raw value while connected. Written from 0.1.19.
        var network: String? = nil

        /// From `state`, else from the title an older version wrote.
        var kind: BridgeStatus {
            state.flatMap(BridgeStatus.init(rawValue:)) ?? BridgeStatus(title: status)
        }

        var isError: Bool {
            kind == .error
        }

        var deviceNetwork: DeviceNetwork? {
            network.flatMap(DeviceNetwork.init(rawValue:))
        }

        /// Errored or standing aside (iPhone on this LAN): doesn't hold the device.
        var holdsDevice: Bool {
            kind != .error && kind != .local
        }
    }

    /// `dir` and `live` are for tests: a scratch folder, and owners that aren't RoamRun.app.
    typealias Liveness = (Entry) -> Bool

    /// Entries whose owner is still a live RoamRun process. Checking the
    /// executable, not just liveness, guards against recycled PIDs — these
    /// PIDs get SIGTERM from `roamrun down` and the app's Stop button.
    static func read(in dir: URL = ProfileStore.directory, live: Liveness = isOwner) -> [UUID: Entry] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("status.json")) else { return [:] }
        return decode(data).filter {
            live($0.value)
        }
    }

    /// Entry by entry: one bad entry (e.g. from another version) mustn't hide the others.
    /// JSONEncoder writes a UUID-keyed dictionary as a flat [key, value, key, value, …] array.
    static func decode(_ data: Data) -> [UUID: Entry] {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [:] }
        var all: [UUID: Entry] = [:]
        for i in stride(from: 0, to: raw.count - 1, by: 2) {
            guard let key = raw[i] as? String, let id = UUID(uuidString: key),
                  let value = raw[i + 1] as? [String: Any], // anything else stops the process, uncaught
                  let d = try? JSONSerialization.data(withJSONObject: value),
                  let e = try? JSONDecoder().decode(Entry.self, from: d) else { continue }
            all[id] = e
        }
        return all
    }

    enum WriteResult: Equatable {
        case written
        case heldBy(Entry)
        case failed(String)
    }

    /// Updates this process's entry, or restores a missing one. Only `claim` may
    /// replace another owner; automatic app claims also defer to an errored/local CLI.
    @discardableResult
    static func write(_ id: UUID, _ entry: Entry?, in dir: URL = ProfileStore.directory, live: Liveness = isOwner,
                      claim: Bool = false, deferToCLI: Bool = false) -> WriteResult
    {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("status.json")
        let fd = open(dir.appendingPathComponent("status.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .failed("can't open status.lock: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0
        else { return .failed("can't lock status.lock: \(String(cString: strerror(errno)))") }
        defer { flock(fd, LOCK_UN) }
        var all = read(in: dir, live: live)
        if let held = all[id],
           !mayReplace(held, with: entry, by: getpid(), claim: claim, deferToCLI: deferToCLI)
        {
            return .heldBy(held)
        }
        // One bridge per device, not per profile: two saved profiles can name the same iPhone.
        if let twin = entry.flatMap({
            sameDevice(as: $0, id: id, in: all, deferToCLI: deferToCLI)
        }) {
            return .heldBy(twin)
        }
        all[id] = entry
        do {
            try JSONEncoder().encode(all).write(to: url, options: .atomic)
        } catch {
            return .failed("can't write status.json: \(error.localizedDescription)")
        }
        // Every atomic write makes a new file: umask would decide its mode otherwise.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return .written
    }

    /// Another profile's healthy bridge for the same (known) UDID.
    /// With `deferToCLI`, a live `roamrun up` on the twin counts in any state, as for the entry itself.
    static func sameDevice(as entry: Entry, id: UUID, in all: [UUID: Entry], deferToCLI: Bool = false) -> Entry? {
        guard entry.holdsDevice, let udid = entry.udid else { return nil }
        return all.first { $0.key != id && ($0.value.holdsDevice || (deferToCLI && $0.value.cli == true))
            && $0.value.udid?.caseInsensitiveCompare(udid) == .orderedSame
        }?.value
    }

    /// Only an explicit claim may take an errored or standing-aside device over.
    static func mayReplace(_ held: Entry, with entry: Entry?, by pid: Int32,
                           claim: Bool = false, deferToCLI: Bool = false) -> Bool
    {
        held.pid == pid || (claim && entry != nil && !held.holdsDevice && !(deferToCLI && held.cli == true))
    }

    /// PID of *another* live process bridging this device. An errored bridge
    /// (e.g. iPhone asleep) doesn't hold the device.
    static func otherOwner(of id: UUID) -> Int32? {
        guard let e = read()[id], e.pid != getpid(), e.holdsDevice else { return nil }
        return e.pid
    }

    static func isOwner(_ e: Entry) -> Bool {
        guard e.pid > 1 else { return false }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(e.pid, &buf, UInt32(buf.count)) > 0 else { return false }
        // This app's own executable (proc_pidpath resolves symlinks). The path alone
        // isn't enough: PIDs are reused, so a dead owner's entry could point at an
        // innocent process.
        let path = buf.withUnsafeBufferPointer {
            String(cString: $0.baseAddress!)
        }
        return path == AppID.ownerExecutable && sameProcess(
            entry: e.started,
            live: startTime(of: e.pid)
        )
    }

    /// This process's start time, written into every entry we own.
    static let myStart = startTime(of: getpid())

    /// Seconds since the epoch, from the kernel; nil when there's no such process.
    static func startTime(of pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    /// Is the process holding that PID now the one that wrote the entry? Both times come
    /// from the kernel, so they match exactly; entries from before 0.1.13 carry none.
    static func sameProcess(entry: Double?, live: Double?) -> Bool {
        guard let entry else { return true }
        guard let live else { return false }
        return abs(live - entry) < 1
    }
}
