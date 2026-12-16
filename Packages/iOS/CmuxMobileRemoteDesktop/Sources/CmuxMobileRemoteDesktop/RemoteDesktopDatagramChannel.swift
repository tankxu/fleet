import CmuxMobileTransport
import Darwin
public import Foundation
import Network

/// A connected UDP path to the Mac: whole datagrams in and out.
public protocol RemoteDesktopDatagramChannel: Sendable {
    /// Received datagrams; finishes when the channel closes.
    var incoming: AsyncStream<Data> { get }
    func send(_ datagram: Data)
    func close()
}

/// Opens the right channel for a host: the in-app Tailscale node for tailnet
/// addresses when it runs, otherwise the system network.
public struct RemoteDesktopDatagramDialer: Sendable {
    let network: RemoteDesktopNetwork

    public init(network: RemoteDesktopNetwork) {
        self.network = network
    }

    public func open(host: String, port: Int) async -> (any RemoteDesktopDatagramChannel)? {
        if CmxTailnetAddress.contains(host), let tailnet = network.tailnet,
           let descriptor = await tailnet.datagramSocket(host: host, port: port) {
            return RemoteDesktopSocketDatagramChannel(descriptor: descriptor)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return RemoteDesktopNetworkDatagramChannel(host: host, port: nwPort)
    }
}

/// UDP over Network.framework.
final class RemoteDesktopNetworkDatagramChannel: RemoteDesktopDatagramChannel, @unchecked Sendable {
    // justification: NWConnection is thread-safe and only touched through its own queue.
    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "dev.fleet.remote-desktop.udp", qos: .userInteractive) // carve-out: NWConnection needs a queue

    init(host: String, port: NWEndpoint.Port) {
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(512))
        incoming = pair.stream
        continuation = pair.continuation
        let parameters = NWParameters.udp
        parameters.serviceClass = .interactiveVideo
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        connection.stateUpdateHandler = { [continuation] state in
            switch state {
            case .failed, .cancelled: continuation.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    func send(_ datagram: Data) {
        connection.send(content: datagram, completion: .idempotent)
    }

    func close() {
        connection.cancel()
        continuation.finish()
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.continuation.yield(data) }
            if error == nil { self.receive() } else { self.continuation.finish() }
        }
    }
}

/// UDP through a datagram socket descriptor from the in-app Tailscale node.
final class RemoteDesktopSocketDatagramChannel: RemoteDesktopDatagramChannel, @unchecked Sendable {
    // justification: the descriptor is written from any thread (send is atomic per
    // datagram) and read only by the reader task; `close` shuts it down once.
    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let descriptor: Int32

    init(descriptor: Int32) {
        self.descriptor = descriptor
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(512))
        incoming = pair.stream
        continuation = pair.continuation
        // A blocking recv loop gets its own thread rather than holding one of
        // Swift concurrency's few cooperative threads.
        let thread = Thread { [continuation] in
            var buffer = [UInt8](repeating: 0, count: 2048)
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
                if count > 0 {
                    continuation.yield(Data(buffer[0..<count]))
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    break // closed (shutdown makes recv return 0) or failed
                }
            }
            continuation.finish()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "dev.fleet.remote-desktop.tailnet-udp"
        thread.start()
    }

    func send(_ datagram: Data) {
        _ = datagram.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
    }

    func close() {
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        continuation.finish()
    }
}
