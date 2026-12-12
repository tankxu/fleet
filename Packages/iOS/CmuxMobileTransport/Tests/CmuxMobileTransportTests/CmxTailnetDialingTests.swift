import CMUXMobileCore
import Foundation
import Testing
@testable import CmuxMobileTransport

@Test func tailnetAddressesAreTheCGNATAndULARanges() {
    #expect(CmxTailnetAddress.contains("100.64.0.1"))
    #expect(CmxTailnetAddress.contains("100.127.255.254"))
    #expect(CmxTailnetAddress.contains("[fd7a:115c:a1e0::1234]"))
    #expect(!CmxTailnetAddress.contains("100.128.0.1"))
    #expect(!CmxTailnetAddress.contains("100.63.255.255"))
    #expect(!CmxTailnetAddress.contains("192.168.1.10"))
    #expect(!CmxTailnetAddress.contains("mac.local"))
    #expect(!CmxTailnetAddress.contains("fd00::1"))
}

private actor RecordingTransport: CmxByteTransport {
    let name: String
    private(set) var connected = false
    private(set) var closed = false
    init(_ name: String) { self.name = name }
    func connect() async throws { connected = true }
    func receive() async throws -> Data? { Data(name.utf8) }
    func send(_ data: Data) async throws {}
    func close() async { closed = true }
}

private struct StubTailnet: CmxTailnetDialing {
    let transport: RecordingTransport?
    func transport(host: String, port: Int) async -> (any CmxByteTransport)? { transport }
}

@Test func aRunningTailnetCarriesTheConnection() async throws {
    let tailnet = RecordingTransport("tailnet")
    let direct = RecordingTransport("direct")
    let transport = CmxTailnetOrDirectByteTransport(tailnet: StubTailnet(transport: tailnet), host: "100.64.0.1",
                                                    port: 1, direct: direct)
    try await transport.connect()
    #expect(try await transport.receive() == Data("tailnet".utf8))
    #expect(await !direct.connected)
    await transport.close()
    #expect(await tailnet.closed)
}

@Test func withoutTheTailnetTheConnectionDialsDirectly() async throws {
    let direct = RecordingTransport("direct")
    let transport = CmxTailnetOrDirectByteTransport(tailnet: StubTailnet(transport: nil), host: "100.64.0.1",
                                                    port: 1, direct: direct)
    try await transport.connect()
    #expect(try await transport.receive() == Data("direct".utf8))
    await transport.close()
    #expect(await direct.closed)
}
