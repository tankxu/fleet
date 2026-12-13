import Darwin
import Foundation

/// Everything the twin models need from the outside world, assembled once at
/// the app's composition root and passed down.
///
/// ```swift
/// let services = TwinServices(location: TwinAdminLocation(bundleIdentifier: Bundle.main.bundleIdentifier,
///                                                         homeDirectory: FileManager.default.homeDirectoryForCurrentUser),
///                             tokenStore: KeychainTwinOwnerTokenStore(),
///                             runner: TwinProcessRunner(), logger: TwinOSLogger(),
///                             transport: TwinURLSessionTransport(),
///                             openTerminal: { url in … })
/// ```
public struct TwinServices: Sendable {
    /// Registry and keychain locations for this build.
    public let location: TwinAdminLocation
    /// Owner token storage.
    public let tokenStore: any TwinOwnerTokenStoring
    /// Spawns scripts.
    public let runner: any TwinProcessRunning
    /// Event log (never secrets).
    public let logger: any TwinAdminLogging
    /// HTTP for the loopback API.
    public let transport: any TwinHTTPTransport
    /// The user's home directory.
    public let home: String
    /// Opens a terminal window in a directory (slot trust step).
    public let openTerminal: @Sendable (URL) -> Void
    /// Whether a loopback TCP port is free.
    public let portIsFree: @Sendable (Int) -> Bool
    /// The registry store.
    public let registry: TwinRegistryStore

    /// Creates the bundle.
    public init(location: TwinAdminLocation, tokenStore: any TwinOwnerTokenStoring, runner: any TwinProcessRunning,
                logger: any TwinAdminLogging, transport: any TwinHTTPTransport, home: String = NSHomeDirectory(),
                openTerminal: @escaping @Sendable (URL) -> Void,
                portIsFree: @escaping @Sendable (Int) -> Bool = TwinPortProbe.isFree) {
        self.location = location
        self.tokenStore = tokenStore
        self.runner = runner
        self.logger = logger
        self.transport = transport
        self.home = home
        self.openTerminal = openTerminal
        self.portIsFree = portIsFree
        self.registry = TwinRegistryStore(fileURL: location.registryURL)
    }

    /// Script runner for one twin.
    public func scripts(for entry: TwinRegistryEntry) -> TwinScripts {
        TwinScripts(entry: entry, runner: runner, logger: logger)
    }

    /// API client for one twin; reads the owner token from the keychain per request
    /// and proves the listener's identity before sending it.
    public func client(for entry: TwinRegistryEntry) throws -> TwinAPIClient {
        let scripts = scripts(for: entry)
        let store = tokenStore
        let service = location.keychainService(twinID: entry.id)
        return TwinAPIClient(
            endpoint: try TwinAPIEndpoint(port: entry.apiPort),
            token: { try store.token(service: service) },
            verifyInstance: { try await scripts.verifyInstance() },
            transport: transport
        )
    }

    /// Config writer for one twin (check-config before every install).
    public func configWriter(for entry: TwinRegistryEntry) -> TwinConfigWriter {
        let scripts = scripts(for: entry)
        return TwinConfigWriter(checker: { path in try await scripts.checkConfig(at: path) })
    }

    /// Creates `path` (and missing parents) with mode 700 when it does not exist.
    ///
    /// An existing directory is left exactly as it is: `secret.mjs` itself refuses a
    /// parent that is not the user's or is writable by others, and the app must not
    /// silently change the permissions of a directory it did not create.
    public static func ensurePrivateDirectory(_ path: String) throws {
        guard TwinRegistryEntry.isSafeAbsolutePath(path) else { throw TwinScriptFailure(script: "mkdir", code: "path_must_be_absolute", exitCode: 0) }
        if !FileManager.default.fileExists(atPath: path) {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
}

/// Checks whether a loopback TCP port can be bound (on both 127.0.0.1 and ::1,
/// since the gatekeeper also holds the IPv6 port).
public struct TwinPortProbe: Sendable {
    /// Whether `port` is free on 127.0.0.1 and ::1.
    @Sendable public static func isFree(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return canBind(port: UInt16(port), ipv6: false) && canBind(port: UInt16(port), ipv6: true)
    }

    private static func canBind(port: UInt16, ipv6: Bool) -> Bool {
        let fd = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        if ipv6 {
            var on: Int32 = 1
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
            // No IPv6 on this machine counts as free.
            return result == 0 || errno == EADDRNOTAVAIL
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }
}
