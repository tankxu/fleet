import CMUXMobileCore
import Foundation
import Testing
@testable import CmuxMobileRPC

@Suite struct MobileCoreRPCTokenTimeoutTests {



    @Test func timedOutStackTokenGateRetriesAfterBoundedReset() async throws {
        let tokenProvider = CancellationIgnoringTokenProvider()
        let gate = RPCStackTokenGate(timedOutResetNanoseconds: 0)

        do {
            _ = try await gate.token(timeoutNanoseconds: 1) {
                try await tokenProvider.token()
            }
            Issue.record("Expected first token request to time out")
        } catch MobileShellConnectionError.requestTimedOut {
        } catch {
            Issue.record("Expected requestTimedOut, got \(error)")
        }
        #expect(await tokenProvider.startCount == 1)

        do {
            _ = try await gate.token(timeoutNanoseconds: 1) {
                try await tokenProvider.token()
            }
            Issue.record("Expected reset token request to time out")
        } catch MobileShellConnectionError.requestTimedOut {
        } catch {
            Issue.record("Expected requestTimedOut, got \(error)")
        }
        #expect(await tokenProvider.startCount == 2)

        do {
            _ = try await gate.token(timeoutNanoseconds: 1) {
                try await tokenProvider.token()
            }
            Issue.record("Expected retry budget to block a third stuck provider")
        } catch MobileShellConnectionError.requestTimedOut {
        } catch {
            Issue.record("Expected requestTimedOut, got \(error)")
        }
        #expect(await tokenProvider.startCount == 2)

        await tokenProvider.release()
        let token = try await waitForReleasedToken(gate: gate, tokenProvider: tokenProvider)
        #expect(token == "released-token")
        #expect(await tokenProvider.startCount == 3)
    }



    @Test func cancelledStackTokenGateRetriesAfterBoundedReset() async throws {
        let tokenProvider = CancellationIgnoringTokenProvider()
        let gate = RPCStackTokenGate(timedOutResetNanoseconds: 0)

        let first = Task {
            try await gate.token(timeoutNanoseconds: 60 * 1_000_000_000) {
                try await tokenProvider.token()
            }
        }
        await tokenProvider.waitUntilStartCount(1)
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(await tokenProvider.startCount == 1)

        do {
            _ = try await gate.token(timeoutNanoseconds: 1) {
                try await tokenProvider.token()
            }
            Issue.record("Expected reset token request to time out")
        } catch MobileShellConnectionError.requestTimedOut {
        } catch {
            Issue.record("Expected requestTimedOut, got \(error)")
        }
        #expect(await tokenProvider.startCount == 2)

        do {
            _ = try await gate.token(timeoutNanoseconds: 1) {
                try await tokenProvider.token()
            }
            Issue.record("Expected retry budget to block a third stuck provider")
        } catch MobileShellConnectionError.requestTimedOut {
        } catch {
            Issue.record("Expected requestTimedOut, got \(error)")
        }
        #expect(await tokenProvider.startCount == 2)

        await tokenProvider.release()
        let token = try await waitForReleasedToken(gate: gate, tokenProvider: tokenProvider)
        #expect(token == "released-token")
        #expect(await tokenProvider.startCount == 3)
    }

    private func waitForReleasedToken(gate: RPCStackTokenGate, tokenProvider: CancellationIgnoringTokenProvider) async throws -> String {
        for _ in 0..<200 {
            do {
                return try await gate.token(timeoutNanoseconds: 1) {
                    try await tokenProvider.token()
                }
            } catch MobileShellConnectionError.requestTimedOut {
                await Task.yield()
            }
        }
        throw MobileShellConnectionError.requestTimedOut
    }

}
