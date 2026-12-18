import Foundation
import Testing
@testable import CmuxTwins

@Suite struct TwinAPIClientTests {
    @Test(arguments: [
        "http://localhost:8787",
        "http://[::1]:8787",
        "http://127.0.0.2:8787",
        "http://10.0.0.5:8787",
        "http://example.com:8787",
        "http://127.0.0.1.evil.com:8787",
        "http://127.0.0.1@evil.com:8787",
        "http://user:pw@127.0.0.1:8787",
        "https://127.0.0.1:8787",
        "http://127.0.0.1:8787/v1/../x",
        "http://127.0.0.1",
        "http://0x7f000001:8787",
        "http://2130706433:8787",
    ])
    func rejectsAnythingButLoopbackIPv4(_ url: String) {
        #expect(throws: TwinAPIError.notLoopback) { try TwinAPIEndpoint(validating: url) }
    }

    @Test func acceptsLoopbackIPv4() throws {
        #expect(try TwinAPIEndpoint(validating: "http://127.0.0.1:18788").port == 18788)
        #expect(try TwinAPIEndpoint(validating: "http://127.0.0.1:18788/").baseURL.absoluteString == "http://127.0.0.1:18788")
    }

    @Test func requestsGoOnlyTo127AndCarryTokenOnlyAfterInstanceProof() async throws {
        let transport = RecordingTransport(body: #"{"ok":true,"channels":{"api":true},"active_tasks":0,"pid":42,"ancestors":{"ok":true,"problems":[],"count":0}}"#)
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788),
                                   token: { TwinSecret("wta_owner") }, verifyInstance: { true }, transport: transport)
        let health = try await client.health()
        #expect(health.pid == 42)
        #expect(health.channels == ["api": true])
        let request = try #require(await transport.requests.first)
        #expect(request.url?.host == "127.0.0.1")
        #expect(request.url?.port == 18788)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer wta_owner")
        #expect(request.value(forHTTPHeaderField: "Origin") == nil)
    }

    @Test func noTokenIsSentWhenTheListenerCannotProveItIsTheGatekeeper() async throws {
        let transport = RecordingTransport()
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788),
                                   token: { TwinSecret("wta_owner") }, verifyInstance: { false }, transport: transport)
        await #expect(throws: TwinAPIError.instanceNotVerified) { try await client.slots() }
        #expect(await transport.requests.isEmpty)
    }

    @Test func responseFromAnotherHostIsRejected() async throws {
        let transport = RecordingTransport(responseURL: URL(string: "http://evil.example:80/v1/health"))
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788),
                                   token: { TwinSecret("wta_owner") }, verifyInstance: { true }, transport: transport)
        await #expect(throws: TwinAPIError.notLoopback) { try await client.health() }
    }

    @Test func revokedTokenSurfacesAsHttpError() async throws {
        let transport = RecordingTransport(status: 401, body: #"{"error":"token_revoked"}"#)
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788),
                                   token: { TwinSecret("wta_owner") }, verifyInstance: { true }, transport: transport)
        await #expect(throws: TwinAPIError.http(401, "token_revoked")) { try await client.tasks() }
    }

    @Test func missingTokenFailsBeforeSending() async throws {
        let transport = RecordingTransport()
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788),
                                   token: { nil }, verifyInstance: { true }, transport: transport)
        await #expect(throws: TwinAPIError.noToken) { try await client.alerts() }
        #expect(await transport.requests.isEmpty)
    }

    @Test func slotsDecodeAdminShape() async throws {
        let body = #"{"slots":[{"profile":"research","slot":"slot-2","busy":true,"task":{"id":9,"type":"research","status":"running"},"session_id":"6f1d0c1e-1111-2222-3333-444455556666","isolated":true,"isolated_reason":"cleanup_failed","trusted":false,"ancestor_problems":["/x/slot-2：槽位不存在"]}]}"#
        let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 18788), token: { TwinSecret("t") }, verifyInstance: { true },
                                   transport: RecordingTransport(body: body))
        let slot = try #require(try await client.slots().first)
        #expect(slot.taskID == 9 && slot.isolated && slot.isolatedReason == "cleanup_failed" && slot.trusted == false && slot.isMissing)
        #expect(slot.number == 2)
    }

    @Test func transcriptPathIsDerivedFromSlotAndSession() {
        let task = TwinTaskSummary(id: 3, type: "research", status: "done", slot: "research/slot-1", sessionID: "6f1d0c1e-1111-2222-3333-444455556666")
        #expect(task.transcriptPath(runtimeDir: "/Users/Shared/work-twin", home: "/Users/tank")
                == "/Users/tank/.claude/projects/-Users-Shared-work-twin-profiles-research-slot-1/6f1d0c1e-1111-2222-3333-444455556666.jsonl")
        #expect(TwinTaskSummary(id: 3, type: "x", status: "y", slot: "research/slot-1", sessionID: "../../etc").transcriptPath(runtimeDir: "/r", home: "/h") == nil)
    }
}
