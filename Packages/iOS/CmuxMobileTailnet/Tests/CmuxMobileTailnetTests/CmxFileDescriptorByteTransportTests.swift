import Darwin
import Foundation
import Testing
@testable import CmuxMobileTailnet

private func socketPair() throws -> (Int32, Int32) {
    var fds: [Int32] = [0, 0]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (fds[0], fds[1])
}

@Test func bytesCrossTheSocketBothWays() async throws {
    let (a, b) = try socketPair()
    let left = CmxFileDescriptorByteTransport(descriptor: a)
    let right = CmxFileDescriptorByteTransport(descriptor: b)
    try await left.connect()
    try await left.send(Data("ping".utf8))
    #expect(try await right.receive() == Data("ping".utf8))
    try await right.send(Data("pong".utf8))
    #expect(try await left.receive() == Data("pong".utf8))
    await left.close()
    #expect(try await right.receive() == nil)
    await right.close()
}

@Test func closingWakesAPendingReceive() async throws {
    let (a, b) = try socketPair()
    let transport = CmxFileDescriptorByteTransport(descriptor: a)
    let pending = Task { try await transport.receive() }
    try await Task.sleep(for: .milliseconds(50))
    await transport.close()
    #expect(try await pending.value == nil)
    close(b)
}

@Test func statusJSONReadsTheLoginURLAndAddresses() throws {
    let json = Data("""
    {"BackendState":"NeedsLogin","AuthURL":"https://login.tailscale.com/a/abc","TailscaleIPs":null,
     "Self":{"DNSName":""},"CurrentTailnet":null}
    """.utf8)
    let status = try TailnetNodeStatus(json: json)
    #expect(status.backendState == "NeedsLogin")
    #expect(status.authURL == URL(string: "https://login.tailscale.com/a/abc"))
    #expect(status.addresses.isEmpty)
    #expect(status.dnsName == nil)

    let running = try TailnetNodeStatus(json: Data("""
    {"BackendState":"Running","AuthURL":"","TailscaleIPs":["100.101.102.103","fd7a:115c:a1e0::1"],
     "Self":{"DNSName":"fleet-iphone.tail1234.ts.net."},"CurrentTailnet":{"Name":"user@example.com"}}
    """.utf8))
    #expect(running.authURL == nil)
    #expect(running.addresses == ["100.101.102.103", "fd7a:115c:a1e0::1"])
    #expect(running.tailnetName == "user@example.com")
}
