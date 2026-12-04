import Darwin
import Foundation

// `fleet device …`: the device bridge. The app holds the bridges and the saved
// devices (`device.*` socket methods); building, installing, launching and
// screenshots run here, in the caller's terminal, against the UDID the app knows.
extension CMUXCLI {
    static let deviceUsage = String(
        localized: "cli.device.usage",
        defaultValue: """
        Usage: fleet device <command> [options]

        Run and debug on a paired iPhone or iPad from Xcode when it is on another network, over Tailscale.
        Fleet stands in for the device on this Mac's network and relays Xcode's connection to it.

        Setting up (the device on this Mac's Wi-Fi, unlocked, paired with this Mac's Xcode once):
          scan [--seconds N] [--json]   Paired devices announcing themselves here, with their Tailscale peer.
          add <device-from-scan> [--tailscale <peer> | --address <ip>] [--name <name>] [--no-start]
                                        Save one and start its bridge.
          open                          Show the Devices window.

        Bridges:
          list [--json]                 Saved devices and their bridges.
          status [<device>] [--wait <s>] [--json]
                                        Exits 0 when Xcode can reach the device (ready, or on this Wi-Fi).
          up <device> [--wait <s>]      Start its bridge (kept on across restarts).
          down <device>                 Stop it.
          reconnect                     Restart every bridge that is on (after sleep or a network change).
          find-port <device>            Look for its RemotePairing port again (after the device restarted).
          rename <device> <name> | remove <device>
          doctor [--json]               Check this Mac, Tailscale and each device; says what to fix.
          log [--limit N]               Recent bridge activity.

        On the device (the bridge ready, or the device on this Wi-Fi):
          udid <device>                 Its UDID, for xcodebuild -destination id=… or devicectl --device.
          run [<device>] [--scheme S] [--workspace W | --project P] [--configuration C] [--logs]
                                        In a project folder: build, install and launch.
          install <device> <path.app|path.ipa>
          launch <device> <bundle-id> [--logs]
          logs <device> <bundle-id>     Relaunch the app and stream its output until Ctrl-C.
          screenshot <device> [file.png]

        <device> is the saved name (any case, or a unique prefix) or a UDID prefix; with one saved device it
        may be left out.
        """
    )

    func runDeviceCommand(_ args: [String], client: SocketClient, jsonOutput: Bool) throws {
        guard let subcommand = args.first?.lowercased() else {
            print(Self.deviceUsage)
            return
        }
        let rest = Array(args.dropFirst())
        let words = rest.filter { !$0.hasPrefix("-") }
        switch subcommand {
        case "help", "--help", "-h":
            print(Self.deviceUsage)
        case "open":
            _ = try client.sendV2(method: "device.open")
            if !jsonOutput { print("OK") }
        case "list", "ls":
            let payload = try client.sendV2(method: "device.list")
            if jsonOutput {
                print(jsonString(payload))
                return
            }
            let devices = payload["devices"] as? [[String: Any]] ?? []
            if devices.isEmpty {
                print(String(localized: "cli.device.list.empty",
                             defaultValue: "No devices saved. With the device on this Mac's Wi-Fi: fleet device scan, then fleet device add."))
            }
            for device in devices {
                print(Self.deviceLine(device))
            }
        case "status":
            try runDeviceStatus(rest, client: client, jsonOutput: jsonOutput)
        case "up", "start":
            let device = try sendDevice("device.up", words.first, client: client)
            try waitIfAsked(rest, device: device, client: client, jsonOutput: jsonOutput)
        case "down", "stop":
            let device = try sendDevice("device.down", words.first, client: client)
            print(jsonOutput ? jsonString(device) : Self.deviceLine(device))
        case "reconnect":
            let payload = try client.sendV2(method: "device.reconnect")
            if jsonOutput {
                print(jsonString(payload))
            } else {
                (payload["devices"] as? [[String: Any]] ?? []).forEach { print(Self.deviceLine($0)) }
            }
        case "remove", "rm":
            guard let handle = words.first else { throw CLIError(message: "Usage: fleet device remove <device>") }
            let payload = try client.sendV2(method: "device.remove", params: ["device": handle])
            print(jsonOutput ? jsonString(payload) : "Removed \(payload["removed"] as? String ?? handle)")
        case "rename":
            guard words.count >= 2 else { throw CLIError(message: "Usage: fleet device rename <device> <new name>") }
            let payload = try client.sendV2(method: "device.rename",
                                            params: ["device": words[0], "name": words.dropFirst().joined(separator: " ")])
            print(jsonOutput ? jsonString(payload) : Self.deviceLine(payload))
        case "find-port":
            let payload = try client.sendV2(method: "device.find_port", params: ["device": words.first ?? ""],
                                            responseTimeout: 160)
            print(jsonOutput ? jsonString(payload) : (payload["result"] as? String ?? ""))
        case "scan":
            try runDeviceScan(rest, client: client, jsonOutput: jsonOutput)
        case "add":
            try runDeviceAdd(rest, client: client, jsonOutput: jsonOutput)
        case "doctor":
            try runDeviceDoctor(client: client, jsonOutput: jsonOutput)
        case "log":
            let (limit, _) = parseOption(rest, name: "--limit")
            let payload = try client.sendV2(method: "device.log", params: ["limit": Int(limit ?? "") ?? 80])
            if jsonOutput {
                print(jsonString(payload))
            } else {
                (payload["lines"] as? [String] ?? []).forEach { print($0) }
            }
        case "udid":
            let device = try sendDevice("device.resolve", words.first, client: client)
            guard let udid = device["udid"] as? String else {
                throw CLIError(message: "\(device["name"] as? String ?? "The device")'s UDID isn't known yet: start its bridge once (fleet device up).")
            }
            print(udid)
        case "run":
            try runDeviceRun(rest, client: client)
        case "install":
            guard words.count >= 2 else { throw CLIError(message: "Usage: fleet device install <device> <path.app|path.ipa>") }
            let udid = try reachableUDID(words[0], client: client)
            try deviceInstall(udid: udid, path: resolvePath(words[1]))
        case "launch":
            guard words.count >= 2 else { throw CLIError(message: "Usage: fleet device launch <device> <bundle-id> [--logs]") }
            let udid = try reachableUDID(words[0], client: client)
            deviceLaunch(udid: udid, bundleID: words[1], console: hasFlag(rest, name: "--logs"))
        case "logs":
            guard words.count >= 2 else { throw CLIError(message: "Usage: fleet device logs <device> <bundle-id>") }
            let udid = try reachableUDID(words[0], client: client)
            deviceLaunch(udid: udid, bundleID: words[1], console: true)
        case "screenshot":
            try runDeviceScreenshot(words, client: client)
        default:
            throw CLIError(message: "Unknown device command \(subcommand). Run `fleet device help`.")
        }
    }

    // MARK: Bridges

    private func sendDevice(_ method: String, _ handle: String?, client: SocketClient) throws -> [String: Any] {
        try client.sendV2(method: method, params: ["device": handle ?? ""])
    }

    static func deviceLine(_ device: [String: Any]) -> String {
        let name = device["name"] as? String ?? "?"
        let state = device["state_title"] as? String ?? device["state"] as? String ?? ""
        let address = device["address"] as? String ?? ""
        var line = "\(name)\t\(state)\t\(address)"
        if let udid = device["udid"] as? String { line += "\t\(udid)" }
        if let detail = device["detail"] as? String, !detail.isEmpty { line += "\n    \(detail)" }
        return line
    }

    private func runDeviceStatus(_ rest: [String], client: SocketClient, jsonOutput: Bool) throws {
        let (wait, remaining) = parseOption(rest, name: "--wait")
        let handle = remaining.first { !$0.hasPrefix("-") }
        if handle == nil, wait == nil {
            let payload = try client.sendV2(method: "device.list")
            let devices = payload["devices"] as? [[String: Any]] ?? []
            if devices.count != 1 {
                if jsonOutput { print(jsonString(payload)) } else { devices.forEach { print(Self.deviceLine($0)) } }
                if !devices.contains(where: { $0["reachable"] as? Bool == true }) { exit(1) }
                return
            }
        }
        let device = try pollDevice(handle, wait: wait.flatMap(Double.init) ?? 0, client: client)
        print(jsonOutput ? jsonString(device) : Self.deviceLine(device))
        if device["reachable"] as? Bool != true { exit(1) }
    }

    private func waitIfAsked(_ rest: [String], device: [String: Any], client: SocketClient, jsonOutput: Bool) throws {
        let (wait, _) = parseOption(rest, name: "--wait")
        guard let seconds = wait.flatMap(Double.init), seconds > 0 else {
            print(jsonOutput ? jsonString(device) : Self.deviceLine(device))
            return
        }
        let final = try pollDevice(device["id"] as? String, wait: seconds, client: client)
        print(jsonOutput ? jsonString(final) : Self.deviceLine(final))
        if final["reachable"] as? Bool != true { exit(1) }
    }

    /// The device, polled until Xcode can reach it, it needs attention, or `wait` runs out.
    private func pollDevice(_ handle: String?, wait: Double, client: SocketClient) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(min(max(wait, 0), 600))
        var device = try sendDevice("device.resolve", handle, client: client)
        while Date() < deadline, device["reachable"] as? Bool != true, device["state"] as? String != "error" {
            usleep(1_000_000)
            device = try sendDevice("device.resolve", handle, client: client)
        }
        return device
    }

    private func runDeviceScan(_ rest: [String], client: SocketClient, jsonOutput: Bool) throws {
        let (seconds, _) = parseOption(rest, name: "--seconds")
        let payload = try client.sendV2(method: "device.scan", params: ["seconds": Double(seconds ?? "") ?? 4],
                                        responseTimeout: 70)
        if jsonOutput {
            print(jsonString(payload))
            return
        }
        let candidates = payload["candidates"] as? [[String: Any]] ?? []
        if candidates.isEmpty {
            print(String(localized: "cli.device.scan.none",
                         defaultValue: "No paired device answered. Unlock it on this Mac's Wi-Fi (paired with this Mac's Xcode once) and scan again."))
        }
        for candidate in candidates {
            let host = candidate["host"] as? String ?? "?"
            let kind = (candidate["kind"] as? String).map { " (\($0))" } ?? ""
            var line = "\(host)\(kind)\tinstance \(candidate["instance"] as? String ?? "")"
            if let saved = candidate["savedAs"] as? String {
                line += "\tsaved as \(saved)"
            } else if let peer = candidate["peer"] as? [String: Any], let name = peer["name"] as? String {
                line += "\tTailscale: \(name)"
                line += "\n    fleet device add \(Self.shellQuote(host)) --tailscale \(Self.shellQuote(name))"
            } else {
                line += "\tTailscale peer not known: pass --tailscale <peer>"
            }
            print(line)
        }
        if let error = payload["meshError"] as? String {
            print("Tailscale: \(error)")
        }
        let peers = payload["peers"] as? [[String: Any]] ?? []
        if !peers.isEmpty {
            print("\nTailscale peers:")
            for peer in peers {
                let online = peer["online"] as? Bool == true ? "online" : "offline"
                print("  \(peer["name"] as? String ?? "?")\t\(peer["address"] as? String ?? "")\t\(peer["os"] as? String ?? "")\t\(online)")
            }
        }
    }

    private func runDeviceAdd(_ rest: [String], client: SocketClient, jsonOutput: Bool) throws {
        let (peer, r0) = parseOption(rest, name: "--tailscale")
        let (address, r1) = parseOption(r0, name: "--address")
        let (name, r2) = parseOption(r1, name: "--name")
        guard let instance = r2.first(where: { !$0.hasPrefix("-") }) else {
            throw CLIError(message: "Usage: fleet device add <device-from-scan> [--tailscale <peer> | --address <ip>] [--name <name>] [--no-start]")
        }
        var params: [String: Any] = ["instance": instance, "start": !hasFlag(rest, name: "--no-start")]
        if let peer { params["tailscale"] = peer }
        if let address { params["address"] = address }
        if let name { params["name"] = name }
        // The app scans first when it hasn't since launch: a plain `add` after a scan in the window works too.
        do {
            let payload = try client.sendV2(method: "device.add", params: params, responseTimeout: 70)
            print(jsonOutput ? jsonString(payload) : "Added " + Self.deviceLine(payload))
        } catch let error as CLIError where error.message.contains("in the last scan") {
            _ = try client.sendV2(method: "device.scan", params: ["seconds": 4.0], responseTimeout: 70)
            let payload = try client.sendV2(method: "device.add", params: params, responseTimeout: 70)
            print(jsonOutput ? jsonString(payload) : "Added " + Self.deviceLine(payload))
        }
    }

    private func runDeviceDoctor(client: SocketClient, jsonOutput: Bool) throws {
        let payload = try client.sendV2(method: "device.doctor", responseTimeout: 70)
        if jsonOutput {
            print(jsonString(payload))
        } else {
            var scope = ""
            for check in payload["checks"] as? [[String: Any]] ?? [] {
                let thisScope = check["scope"] as? String ?? ""
                if thisScope != scope {
                    scope = thisScope
                    print(scope == "mac" ? "This Mac" : "\n\(scope)")
                }
                let mark: String
                switch check["result"] as? String {
                case "ok": mark = "✓"
                case "warning": mark = "!"
                default: mark = "✗"
                }
                print(" \(mark) \(check["message"] as? String ?? "")")
                if let fix = check["fix"] as? String { print("     → \(fix)") }
            }
        }
        if payload["healthy"] as? Bool != true { exit(1) }
    }

    // MARK: On the device

    /// The device's UDID once Xcode can reach it (bridge ready, or on this Wi-Fi) and it is unlocked.
    private func reachableUDID(_ handle: String?, client: SocketClient) throws -> String {
        let device = try sendDevice("device.resolve", handle, client: client)
        let name = device["name"] as? String ?? "The device"
        guard let udid = device["udid"] as? String else {
            throw CLIError(message: "\(name)'s UDID isn't known yet: start its bridge once (fleet device up \(Self.shellQuote(name)) --wait 60).")
        }
        let core = Self.coreDeviceState(udid)
        guard let core, core != "unavailable" else {
            let state = device["state_title"] as? String ?? ""
            throw CLIError(message: "Xcode can't reach \(name) (\(core ?? "unknown"); bridge: \(state)). If it is away, start the bridge: fleet device up \(Self.shellQuote(name)) --wait 60; otherwise run fleet device doctor.")
        }
        if Self.devicectlJSON(["device", "info", "lockState", "--device", udid], timeout: 20)?["passcodeRequired"] as? Bool == true {
            throw CLIError(message: "\(name) is locked: unlock it and keep the screen on.")
        }
        return udid
    }

    private func runDeviceRun(_ rest: [String], client: SocketClient) throws {
        let (scheme, r0) = parseOption(rest, name: "--scheme")
        let (workspace, r1) = parseOption(r0, name: "--workspace")
        let (project, r2) = parseOption(r1, name: "--project")
        let (configuration, r3) = parseOption(r2, name: "--configuration")
        let handle = r3.first { !$0.hasPrefix("-") }
        let udid = try reachableUDID(handle, client: client)
        let container: [String]
        if let workspace {
            container = ["-workspace", workspace]
        } else if let project {
            container = ["-project", project]
        } else {
            let here = (try? FileManager.default.contentsOfDirectory(atPath: ".")) ?? []
            let workspaces = here.filter { $0.hasSuffix(".xcworkspace") }
            let projects = here.filter { $0.hasSuffix(".xcodeproj") }
            if workspaces.count == 1 {
                container = ["-workspace", workspaces[0]]
            } else if workspaces.isEmpty, projects.count == 1 {
                container = ["-project", projects[0]]
            } else if workspaces.isEmpty, projects.isEmpty {
                throw CLIError(message: "No .xcworkspace or .xcodeproj here: cd into the project, or pass --workspace / --project.")
            } else {
                throw CLIError(message: "More than one project here: \((workspaces + projects).joined(separator: ", ")). Pass --workspace or --project.")
            }
        }
        let chosen: String
        if let scheme {
            chosen = scheme
        } else {
            let list = Self.captured("/usr/bin/xcrun", ["xcodebuild", "-list", "-json"] + container)
            let root = (try? JSONSerialization.jsonObject(with: Data(list.out.utf8))) as? [String: Any]
            let schemes = ((root?["workspace"] ?? root?["project"]) as? [String: Any])?["schemes"] as? [String] ?? []
            guard schemes.count == 1 else {
                throw CLIError(message: schemes.isEmpty ? "Couldn't list the schemes; pass --scheme." : "Which scheme? \(schemes.joined(separator: ", ")). Pass --scheme.")
            }
            chosen = schemes[0]
        }
        let build = ["/usr/bin/xcrun", "xcodebuild"] + container + [
            "-scheme", chosen, "-configuration", configuration ?? "Debug",
            "-destination", "id=\(udid)", "-allowProvisioningUpdates",
        ]
        print("Building \(chosen)…")
        guard Self.visible(build + ["-quiet", "build"]) == 0 else { throw CLIError(message: "The build failed (see above).") }
        let settings = Self.captured(build[0], Array(build.dropFirst()) + ["-showBuildSettings", "-json"])
        let targets = (try? JSONSerialization.jsonObject(with: Data(settings.out.utf8))) as? [[String: Any]] ?? []
        guard let app = Self.appTarget(in: targets, scheme: chosen),
              let dir = app["TARGET_BUILD_DIR"], let wrapper = app["WRAPPER_NAME"] else {
            throw CLIError(message: "Built, but couldn't find the .app in the build settings.")
        }
        let path = (dir as NSString).appendingPathComponent(wrapper)
        guard let bundleID = NSDictionary(contentsOfFile: (path as NSString).appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String else {
            throw CLIError(message: "Built, but \(path) has no bundle identifier.")
        }
        _ = try reachableUDID(udid, client: client)
        print("Installing \(wrapper)…")
        guard Self.visible(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid, path]) == 0 else {
            throw CLIError(message: "The install failed (see above).")
        }
        print("Launching \(bundleID)…")
        deviceLaunch(udid: udid, bundleID: bundleID, console: hasFlag(rest, name: "--logs"))
    }

    /// The target `run` installs: an application (not an extension or a watch app), the scheme's own first.
    static func appTarget(in targets: [[String: Any]], scheme: String) -> [String: String]? {
        let apps = targets.compactMap { $0["buildSettings"] as? [String: String] }
            .filter { $0["WRAPPER_EXTENSION"] == "app" && $0["PLATFORM_NAME"] != "watchos" }
        let real = apps.filter { $0["PRODUCT_TYPE"] == "com.apple.product-type.application" }
        let pool = real.isEmpty ? apps : real
        return pool.first { $0["TARGET_NAME"] == scheme } ?? pool.first
    }

    private func deviceInstall(udid: String, path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { throw CLIError(message: "No such file: \(path)") }
        let lower = path.lowercased().trimmingCharacters(in: ["/"])
        guard lower.hasSuffix(".app") || lower.hasSuffix(".ipa") else { throw CLIError(message: "\(path) is not an .app or .ipa") }
        var target = path
        var unpacked: URL?
        if lower.hasSuffix(".ipa") {
            // devicectl documents .app bundles: unpack the archive and hand it the .app inside.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-ipa-\(UUID().uuidString)")
            unpacked = dir
            guard Self.captured("/usr/bin/ditto", ["-x", "-k", path, dir.path]).status == 0 else {
                throw CLIError(message: "Couldn't unpack \(path).")
            }
            let payload = dir.appendingPathComponent("Payload")
            guard let app = (try? FileManager.default.contentsOfDirectory(atPath: payload.path))?.first(where: { $0.hasSuffix(".app") }),
                  payload.appendingPathComponent(app).resolvingSymlinksInPath().path.hasPrefix(dir.resolvingSymlinksInPath().path + "/") else {
                try? FileManager.default.removeItem(at: dir)
                throw CLIError(message: "\(path) has no Payload/*.app inside.")
            }
            target = payload.appendingPathComponent(app).path
        }
        let status = Self.visible(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid, target])
        if let unpacked { try? FileManager.default.removeItem(at: unpacked) }
        if status != 0 { throw CLIError(message: "The install failed (see above).") }
    }

    /// Hands over to devicectl so Ctrl-C reaches it. With `console`, print and os_log stream here.
    private func deviceLaunch(udid: String, bundleID: String, console: Bool) -> Never {
        if console {
            setenv("DEVICECTL_CHILD_OS_ACTIVITY_DT_MODE", "enable", 1)
        }
        let argv = ["/usr/bin/xcrun", "devicectl", "device", "process", "launch"] + (console ? ["--console"] : [])
            + ["--terminate-existing", "--device", udid, bundleID]
        var cargs = argv.map { strdup($0) } + [nil]
        execv(argv[0], &cargs)
        fputs("could not run xcrun: \(String(cString: strerror(errno)))\n", stderr)
        exit(1)
    }

    private func runDeviceScreenshot(_ words: [String], client: SocketClient) throws {
        let udid = try reachableUDID(words.first, client: client)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let file = URL(fileURLWithPath: words.count >= 2 ? resolvePath(words[1]) : "device-\(formatter.string(from: Date())).png")
            .standardizedFileURL
        guard file.pathExtension.lowercased() == "png" else { throw CLIError(message: "The file must end in .png") }
        let capture = ["devicectl", "--quiet", "--timeout", "60", "device", "capture", "screenshot", "--device", udid, "--destination", file.path]
        var result = Self.captured("/usr/bin/xcrun", capture)
        if result.status != 0, result.err.contains("CoreDeviceError") {
            sleep(2) // the control channel rebuilds every ~42 s: once more
            result = Self.captured("/usr/bin/xcrun", capture)
        }
        guard result.status == 0, FileManager.default.fileExists(atPath: file.path) else {
            throw CLIError(message: "Screenshot failed: \(result.err.split(separator: "\n").first.map(String.init) ?? "devicectl exited \(result.status)")")
        }
        print(file.path)
    }

    // MARK: Helpers

    /// CoreDevice's tunnel state for the UDID ("connected", "disconnected", "unavailable"), or nil.
    static func coreDeviceState(_ udid: String) -> String? {
        guard let devices = devicectlJSON(["list", "devices"], timeout: 30)?["devices"] as? [[String: Any]] else { return nil }
        let device = devices.first {
            ($0["hardwareProperties"] as? [String: Any])?["udid"].flatMap { $0 as? String }?
                .caseInsensitiveCompare(udid) == .orderedSame
        }
        return (device?["connectionProperties"] as? [String: Any])?["tunnelState"] as? String
    }

    static func devicectlJSON(_ args: [String], timeout: Int) -> [String: Any]? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        _ = captured("/usr/bin/xcrun", ["devicectl", "--quiet", "--timeout", "\(timeout)"] + args + ["--json-output", out.path])
        guard let data = try? Data(contentsOf: out),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return root["result"] as? [String: Any]
    }

    static func captured(_ path: String, _ args: [String]) -> (status: Int32, out: String, err: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        let out = Pipe(), err = Pipe()
        task.standardOutput = out
        task.standardError = err
        do { try task.run() } catch { return (-1, "", error.localizedDescription) }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    /// Runs a tool with its output going straight to this terminal.
    static func visible(_ argv: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: argv[0])
        task.arguments = Array(argv.dropFirst())
        do { try task.run() } catch { return -1 }
        task.waitUntilExit()
        return task.terminationStatus
    }

    static func shellQuote(_ word: String) -> String {
        word.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } ? word
            : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
