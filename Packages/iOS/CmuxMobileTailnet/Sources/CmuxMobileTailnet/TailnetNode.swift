import Darwin
import Foundation
import TailscaleC

/// What the node's status JSON (`ipnstate.Status`) says, reduced to what Fleet shows.
struct TailnetNodeStatus: Equatable, Sendable {
    /// `NoState`, `NeedsLogin`, `NeedsMachineAuth`, `Starting`, `Running`, `Stopped`.
    var backendState: String
    /// The login page to open while the state is `NeedsLogin`.
    var authURL: URL?
    var addresses: [String]
    var dnsName: String?
    var tailnetName: String?

    init(json: Data) throws {
        let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] ?? [:]
        backendState = object["BackendState"] as? String ?? "NoState"
        authURL = (object["AuthURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        addresses = object["TailscaleIPs"] as? [String] ?? []
        let me = object["Self"] as? [String: Any]
        dnsName = (me?["DNSName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        tailnetName = (object["CurrentTailnet"] as? [String: Any])?["Name"] as? String
    }
}

enum TailnetNodeError: Error, Equatable, Sendable {
    case call(String, String)
}

/// One libtailscale server (a tsnet node with userspace networking).
///
/// Every call blocks, so callers run them off the main actor. libtailscale
/// guards its handle table itself, so calls may come from any thread.
final class TailnetNode: Sendable {
    private let handle: tailscale

    /// Creates the node; nothing connects before ``start()``.
    ///
    /// - Parameters:
    ///   - directory: Where the node keeps its keys and state.
    ///   - hostname: The machine name it asks for on the tailnet.
    ///   - logDescriptor: Where tsnet writes its log, or -1 to drop it.
    init(directory: URL, hostname: String, logDescriptor: Int32) throws {
        handle = tailscale_new()
        try check("set_dir", tailscale_set_dir(handle, directory.path))
        try check("set_hostname", tailscale_set_hostname(handle, hostname))
        try check("set_logfd", tailscale_set_logfd(handle, logDescriptor))
    }

    /// Connects to the control server and, without stored keys, starts an
    /// interactive login (``status()`` then carries the login URL).
    func start() throws {
        try check("start", tailscale_start(handle))
    }

    func status() throws -> TailnetNodeStatus {
        var json: UnsafeMutablePointer<CChar>?
        try check("status_json", tailscale_status_json(handle, &json))
        guard let json else { throw TailnetNodeError.call("status_json", "empty") }
        defer { free(json) }
        return try TailnetNodeStatus(json: Data(bytes: json, count: strlen(json)))
    }

    /// A TCP connection to `address` ("100.x.y.z:port", "[fd7a::1]:port") as a socket descriptor.
    func dial(_ address: String) throws -> Int32 {
        var connection: tailscale_conn = -1
        try check("dial", tailscale_dial(handle, "tcp", address, &connection))
        return connection
    }

    /// A UDP path to `address` as a datagram socket descriptor: one `send`
    /// is one datagram. Needs Fleet's libtailscale patch that hands UDP
    /// connections over as `SOCK_DGRAM` socket pairs (see
    /// scripts/libtailscale-udp-dgram.patch); a stream pair would merge datagrams.
    func dialUDP(_ address: String) throws -> Int32 {
        var connection: tailscale_conn = -1
        try check("dial_udp", tailscale_dial(handle, "udp", address, &connection))
        return connection
    }

    func close() {
        _ = tailscale_close(handle)
    }

    private func check(_ call: String, _ result: Int32) throws {
        guard result != 0 else { return }
        var buffer = [CChar](repeating: 0, count: 512)
        _ = tailscale_errmsg(handle, &buffer, buffer.count)
        throw TailnetNodeError.call(call, String(cString: buffer))
    }
}
