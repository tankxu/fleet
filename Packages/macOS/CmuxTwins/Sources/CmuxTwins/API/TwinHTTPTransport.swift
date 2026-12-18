import Foundation

/// Sends one GET request. The seam tests use to observe what would be sent.
public protocol TwinHTTPTransport: Sendable {
    /// Performs `request` and returns the body and response.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// ``TwinHTTPTransport`` over an ephemeral `URLSession`: no proxy, no cache,
/// no cookies, no credential storage, redirects refused, short timeouts.
///
/// The body is read as a stream and the size cap is enforced while reading:
/// a listener that sends more than `maxBytes` (or announces it in
/// `Content-Length`) is cut off without buffering the rest.
public final class TwinURLSessionTransport: TwinHTTPTransport {
    private let session: URLSession
    private let maxBytes: Int

    /// Creates the transport.
    ///
    /// - Parameters:
    ///   - timeout: Per-request timeout; the resource timeout is twice this.
    ///   - maxBytes: Largest body accepted.
    public init(timeout: TimeInterval = 4, maxBytes: Int = TwinAPIClient.maxResponseBytes) {
        self.maxBytes = maxBytes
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
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw TwinAPIError.badResponse }
        var buffer = TwinBoundedBuffer(limit: maxBytes)
        if http.expectedContentLength > Int64(maxBytes) {
            bytes.task.cancel()
            throw TwinAPIError.tooLarge
        }
        do {
            for try await byte in bytes { try buffer.append(byte) }
        } catch let error as TwinAPIError {
            bytes.task.cancel()
            throw error
        }
        return (buffer.data, http)
    }
}

/// Never follows a redirect: it could carry the Authorization header elsewhere.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Accumulates a response body and throws as soon as it exceeds its limit.
public struct TwinBoundedBuffer: Sendable {
    /// The bytes so far.
    public private(set) var data = Data()
    /// The limit.
    public let limit: Int

    /// Creates an empty buffer.
    public init(limit: Int) {
        self.limit = limit
    }

    /// Appends one byte.
    ///
    /// - Throws: ``TwinAPIError/tooLarge`` when the limit would be exceeded.
    public mutating func append(_ byte: UInt8) throws {
        guard data.count < limit else { throw TwinAPIError.tooLarge }
        data.append(byte)
    }
}
