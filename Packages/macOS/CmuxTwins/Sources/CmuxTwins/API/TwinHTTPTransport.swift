import Foundation

/// Sends one GET request. The seam tests use to observe what would be sent.
public protocol TwinHTTPTransport: Sendable {
    /// Performs `request` and returns the body and response.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// ``TwinHTTPTransport`` over an ephemeral `URLSession`: no proxy, no cache,
/// no cookies, no credential storage, redirects refused, short timeouts.
public final class TwinURLSessionTransport: TwinHTTPTransport {
    private let session: URLSession

    /// Creates the transport.
    ///
    /// - Parameter timeout: Per-request timeout; the resource timeout is twice this.
    public init(timeout: TimeInterval = 4) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TwinAPIError.badResponse }
        return (data, http)
    }
}

/// Never follows a redirect: it could carry the Authorization header elsewhere.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
