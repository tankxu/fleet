import Foundation

/// Reads a twin's state from its gatekeeper's loopback API (owner-only, read-only endpoints).
///
/// Every authenticated call first proves the listener is this twin's
/// gatekeeper (HMAC challenge via `api-instance.mjs`); until that succeeds no
/// token leaves the app. The token comes from the keychain for each request
/// and is not kept. Responses are capped and used for display only.
///
/// ```swift
/// let client = TwinAPIClient(endpoint: try TwinAPIEndpoint(port: 8787),
///                            token: { try tokens.token(for: id) },
///                            verifyInstance: { await scripts.verifyInstance() },
///                            transport: TwinURLSessionTransport())
/// let health = try await client.health()
/// ```
public actor TwinAPIClient {
    /// Largest response body accepted.
    public static let maxResponseBytes = 2 * 1024 * 1024

    /// The endpoint (always 127.0.0.1).
    public nonisolated let endpoint: TwinAPIEndpoint
    private let token: @Sendable () async throws -> TwinSecret?
    private let verifyInstance: @Sendable () async throws -> Bool
    private let transport: any TwinHTTPTransport
    private var verifiedAt: ContinuousClock.Instant?
    private let verificationLifetime: Duration

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - endpoint: The loopback endpoint.
    ///   - token: Reads the owner token (keychain) per request.
    ///   - verifyInstance: Proves the listener is the gatekeeper; required before any token is sent.
    ///   - transport: Sends requests.
    ///   - verificationLifetime: How long a successful proof is trusted (default 5 s; any
    ///     connection failure or 401/403 also clears it).
    public init(endpoint: TwinAPIEndpoint,
                token: @escaping @Sendable () async throws -> TwinSecret?,
                verifyInstance: @escaping @Sendable () async throws -> Bool,
                transport: any TwinHTTPTransport,
                verificationLifetime: Duration = .seconds(5)) {
        self.endpoint = endpoint
        self.token = token
        self.verifyInstance = verifyInstance
        self.transport = transport
        self.verificationLifetime = verificationLifetime
    }

    /// Unauthenticated `GET /v1/health`: whether anything answers `{ok:true}` on the port.
    public func isResponding() async -> Bool {
        guard let (data, response) = try? await send(path: "/v1/health", authorized: nil),
              response.statusCode == 200,
              (try? JSONValue.parse(data))?["ok"]?.boolValue == true
        else { return false }
        return true
    }

    /// Owner `GET /v1/health`.
    public func health() async throws -> TwinHealth {
        TwinHealth(json: try await authorizedJSON("/v1/health"))
    }

    /// `GET /v1/admin/config`: the effective config with secrets replaced by `{path,set,mode_ok,mtime}`.
    public func adminConfig() async throws -> JSONValue {
        try await authorizedJSON("/v1/admin/config")
    }

    /// `GET /v1/admin/slots`.
    public func slots() async throws -> [TwinSlotStatus] {
        try await authorizedJSON("/v1/admin/slots")["slots"]?.arrayValue?.compactMap(TwinSlotStatus.init(json:)) ?? []
    }

    /// `GET /v1/admin/alerts?limit=` (1…200), already filtered by the gatekeeper.
    public func alerts(limit: Int = 20) async throws -> [String] {
        let limit = min(200, max(1, limit))
        return try await authorizedJSON("/v1/admin/alerts", query: [URLQueryItem(name: "limit", value: String(limit))])["lines"]?
            .arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// `GET /v1/tasks` (owner sees every task, newest 100).
    public func tasks() async throws -> [TwinTaskSummary] {
        try await authorizedJSON("/v1/tasks")["tasks"]?.arrayValue?.compactMap(TwinTaskSummary.init(json:)) ?? []
    }

    /// `GET /v1/audit?since_id=&limit=`.
    public func audit(sinceID: Int, limit: Int = 50) async throws -> TwinAuditPage {
        let json = try await authorizedJSON("/v1/audit", query: [
            URLQueryItem(name: "since_id", value: String(max(0, sinceID))),
            URLQueryItem(name: "limit", value: String(min(500, max(1, limit)))),
        ])
        let rows = json["rows"]?.arrayValue?.compactMap(TwinAuditRow.init(json:)) ?? []
        return TwinAuditPage(rows: rows, nextSinceID: json["next_since_id"]?.intValue ?? sinceID)
    }

    /// Forgets the instance proof (e.g. after the gatekeeper restarted).
    public func resetVerification() {
        verifiedAt = nil
    }

    // MARK: Plumbing

    private func authorizedJSON(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        try await ensureVerified()
        guard let secret = try await token(), !secret.isBlank else { throw TwinAPIError.noToken }
        let (data, response) = try await send(path: path, query: query, authorized: secret)
        let json = (try? JSONValue.parse(data)) ?? .null
        guard response.statusCode == 200 else {
            if response.statusCode == 401 || response.statusCode == 403 { verifiedAt = nil }
            throw TwinAPIError.http(response.statusCode, json["error"]?.stringValue ?? "http_\(response.statusCode)")
        }
        guard json != .null else { throw TwinAPIError.badResponse }
        return json
    }

    private func ensureVerified() async throws {
        if let verifiedAt, ContinuousClock.now - verifiedAt < verificationLifetime { return }
        // A thrown reason (untrusted code, integrity refusal) propagates as is.
        let verified: Bool
        do { verified = try await verifyInstance() } catch {
            verifiedAt = nil
            throw error
        }
        guard verified else {
            verifiedAt = nil
            throw TwinAPIError.instanceNotVerified
        }
        verifiedAt = ContinuousClock.now
    }

    private func send(path: String, query: [URLQueryItem] = [], authorized secret: TwinSecret?) async throws -> (Data, HTTPURLResponse) {
        let url = endpoint.url(path: path, query: query)
        // Defense in depth: never build a request for anything but this loopback endpoint.
        guard endpoint.owns(url) else { throw TwinAPIError.notLoopback }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let secret { request.setValue("Bearer " + secret.reveal(), forHTTPHeaderField: "Authorization") }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as TwinAPIError {
            verifiedAt = nil
            throw error
        } catch {
            // The listener went away: the next token-bearing request must prove itself again.
            verifiedAt = nil
            throw TwinAPIError.unreachable
        }
        guard endpoint.owns(response.url ?? url) else { throw TwinAPIError.notLoopback }
        guard data.count <= Self.maxResponseBytes else { throw TwinAPIError.tooLarge }
        return (data, response)
    }
}
