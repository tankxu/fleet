import CMUXMobileCore
import Foundation
import Testing
@testable import CmuxMobileRPC

@Suite struct MobileCoreRPCHostStatusTokenTimeoutTests {
    @Test func hostStatusProbeDoesNotTouchSlowStackTokenProvider() async throws {
        let tokenProvider = FirstCallHangsTokenProvider()
        let transport = QueuedCancellationProbeTransport()
        let route = try hostPortRoute(kind: .debugLoopback, host: "127.0.0.1", port: 59128)
        let runtime = TestMobileSyncRuntime(
            transportFactory: QueuedCancellationProbeTransportFactory(transport: transport),
            stackAccessTokenProvider: {
                try await tokenProvider.token()
            },
            rpcRequestTimeoutNanoseconds: 60 * 1_000_000_000
        )
        let ticket = try CmxAttachTicket(
            workspaceID: "workspace-main",
            terminalID: "terminal-main",
            macDeviceID: "test-mac",
            macDisplayName: "Test Mac",
            routes: [route],
            expiresAt: Date().addingTimeInterval(60),
            authToken: "ticket-secret"
        )
        let client = MobileCoreRPCClient(
            runtime: runtime,
            route: route,
            ticket: ticket,
            allowsStackAuthFallback: true
        )
        let status = try MobileCoreRPCClient.requestData(
            method: "mobile.host.status",
            params: [:],
            id: "status"
        )

        let statusTask = Task {
            try await client.sendRequest(status, timeoutNanoseconds: 60 * 1_000_000_000)
        }
        let statusSent = try await transport.waitForSentRequestCount(1)
        #expect(statusSent.first?.method == "mobile.host.status")
        #expect(statusSent.first?.stackAccessToken == nil)
        #expect(await tokenProvider.startCount == 0)
        statusTask.cancel()
        await transport.releaseFirstSend()
        _ = try? await statusTask.value
    }



}

private actor ReleasableStatusTokenProvider {
    private var continuation: CheckedContinuation<String?, Never>?
    private var started = false

    func token() async -> String? {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func didStart() -> Bool {
        started
    }

    func release() {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}

private actor ImmediateResponseRecordingTransport: CmxByteTransport {
    private var sentPayloads: [Data] = []
    private var queuedResponses: [Data] = []
    private var receiveWaiters: [CheckedContinuation<Data?, Never>] = []
    private var isClosed = false

    func connect() async throws {}

    func receive() async throws -> Data? {
        guard !isClosed else { return nil }
        if !queuedResponses.isEmpty {
            return queuedResponses.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            receiveWaiters.append(continuation)
        }
    }

    func send(_ data: Data) async throws {
        var buffer = data
        let payloads = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
        sentPayloads.append(contentsOf: payloads)
        for payload in payloads {
            let request = try recordedRPCRequest(from: payload)
            let response = try JSONSerialization.data(withJSONObject: [
                "id": request.id ?? "",
                "ok": true,
                "result": ["status": "ok"],
            ])
            let frame = try MobileSyncFrameCodec.encodeFrame(response)
            if let waiter = receiveWaiters.first {
                receiveWaiters.removeFirst()
                waiter.resume(returning: frame)
            } else {
                queuedResponses.append(frame)
            }
        }
    }

    func close() async {
        isClosed = true
        let waiters = receiveWaiters
        receiveWaiters = []
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }

    func sentRequests() throws -> [RecordedRPCRequest] {
        try sentPayloads.map(recordedRPCRequest(from:))
    }
}

private struct ImmediateResponseRecordingTransportFactory: CmxByteTransportFactory {
    let transport: ImmediateResponseRecordingTransport

    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        transport
    }
}
