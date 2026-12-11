internal import CMUXMobileCore
import Foundation

/// Picks the path when it connects: the in-app tailnet node while it runs,
/// otherwise the ordinary connection (the system Tailscale VPN, if any).
actor CmxTailnetOrDirectByteTransport: CmxByteTransport {
    private let tailnet: any CmxTailnetDialing
    private let host: String
    private let port: Int
    private let direct: any CmxByteTransport
    private var chosen: (any CmxByteTransport)?
    private var isClosed = false

    init(tailnet: any CmxTailnetDialing, host: String, port: Int, direct: any CmxByteTransport) {
        self.tailnet = tailnet
        self.host = host
        self.port = port
        self.direct = direct
    }

    func connect() async throws {
        guard !isClosed else { throw CmxNetworkByteTransportError.alreadyClosed }
        let transport = await tailnet.transport(host: host, port: port) ?? direct
        chosen = transport
        if isClosed {
            await transport.close()
            throw CmxNetworkByteTransportError.alreadyClosed
        }
        try await transport.connect()
    }

    func receive() async throws -> Data? {
        try await connected().receive()
    }

    func send(_ data: Data) async throws {
        try await connected().send(data)
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        await (chosen ?? direct).close()
    }

    private func connected() throws -> any CmxByteTransport {
        guard let chosen else {
            throw isClosed ? CmxNetworkByteTransportError.alreadyClosed : CmxNetworkByteTransportError.notConnected
        }
        return chosen
    }
}
