import Foundation

/// The gatekeeper's loopback API address. Always `http://127.0.0.1:<port>`.
///
/// There is deliberately no way to build an endpoint for another host:
/// `localhost` may resolve to `::1` where another local process can listen
/// (the gatekeeper only guards `127.0.0.1`), and any non-loopback host would
/// send the owner token off the machine.
public struct TwinAPIEndpoint: Sendable, Equatable {
    /// The port.
    public let port: Int

    /// Creates the endpoint for `port`.
    ///
    /// - Throws: ``TwinAPIError/badPort`` outside 1–65535.
    public init(port: Int) throws {
        guard (1...65535).contains(port) else { throw TwinAPIError.badPort }
        self.port = port
    }

    /// Accepts a URL only if it is exactly `http://127.0.0.1:<port>` (optionally with a trailing `/`).
    ///
    /// - Throws: ``TwinAPIError/notLoopback`` for any other scheme, host, user info, path or query.
    public init(validating string: String) throws {
        guard let components = URLComponents(string: string),
              components.scheme == "http",
              components.host == "127.0.0.1",
              components.user == nil, components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil, components.fragment == nil,
              let port = components.port
        else { throw TwinAPIError.notLoopback }
        try self.init(port: port)
    }

    /// `http://127.0.0.1:<port>`.
    public var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// The URL for an API path such as `/v1/health`, with query items.
    func url(path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    /// Whether `url` is on this endpoint (scheme, host and port all match).
    func owns(_ url: URL?) -> Bool {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme == "http" && components.host == "127.0.0.1" && components.port == port
            && components.user == nil && components.password == nil
    }
}
