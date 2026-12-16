import CMUXMobileCore
import Foundation
import Network

/// The Mac's one UDP port for every remote desktop stream.
///
/// Datagrams are routed to their stream by the session tag in the clear
/// header; the stream then authenticates them with its own key, so a datagram
/// with a guessed tag is dropped there. The port is ephemeral and only exists
/// while at least one stream is running.
final class RemoteDesktopUDPEndpoint {
    typealias Handler = (NWConnection, Data) -> Void

    private let queue = DispatchQueue(label: "dev.fleet.remote-desktop.udp")
    private var listener: NWListener?
    private var port: Int?
    private var handlers: [UInt32: Handler] = [:]
    private var connections: [NWConnection] = []

    /// Starts the listener if needed and returns its port.
    func start() async throws -> Int {
        if let port = queue.sync(execute: { self.port }) { return port }
        let listener = try NWListener(using: .udp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        let port: Int = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
                case let .failed(error):
                    resumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        queue.sync {
            self.listener = listener
            self.port = port
        }
        return port
    }

    /// Routes datagrams carrying `tag` to `handler` (called on the endpoint's queue).
    func register(tag: UInt32, handler: @escaping Handler) {
        queue.sync { handlers[tag] = handler }
    }

    /// Stops routing `tag`; closes the port once no stream is left.
    func unregister(tag: UInt32) {
        queue.async {
            self.handlers[tag] = nil
            guard self.handlers.isEmpty else { return }
            self.listener?.cancel()
            self.listener = nil
            self.port = nil
            self.connections.forEach { $0.cancel() }
            self.connections = []
        }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                self.connections.removeAll { $0 === connection }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection else { return }
            if let data, let header = RemoteDesktopDatagram.peekHeader(data), let handler = self.handlers[header.sessionTag] {
                handler(connection, data)
            }
            guard error == nil else { return }
            self.receive(on: connection)
        }
    }
}
