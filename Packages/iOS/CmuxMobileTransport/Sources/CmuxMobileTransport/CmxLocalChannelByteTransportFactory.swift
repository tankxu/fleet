public import CMUXMobileCore

/// Builds encrypted local-network transports (``CmxLocalChannelTransport``
/// over TCP) for `lan` routes.
///
/// The channel key is resolved when the transport connects: the stored
/// pairing for the expected Mac when there is one, otherwise the one-time
/// offer of the QR being scanned. A request with neither fails before dialing.
public struct CmxLocalChannelByteTransportFactory: CmxRouteAwareByteTransportFactory {
    /// The stored pairing credential for a Mac device id, or `nil`.
    public typealias CredentialLookup = @Sendable (String) async -> CmxDevicePairingCredential?

    public let supportedKinds: [CmxAttachTransportKind] = [.lan]
    public var maximumReceiveLength: Int
    public var connectTimeoutNanoseconds: UInt64
    private let credential: CredentialLookup
    private let tailnet: (any CmxTailnetDialing)?

    /// - Parameter tailnet: Dials Tailscale addresses through an in-app node
    ///   when it runs; other addresses, and every address while it does not,
    ///   dial the ordinary way.
    public init(
        maximumReceiveLength: Int = CmxNetworkByteTransport.defaultMaximumReceiveLength,
        connectTimeoutNanoseconds: UInt64 = CmxNetworkByteTransport.defaultConnectTimeoutNanoseconds,
        tailnet: (any CmxTailnetDialing)? = nil,
        credential: @escaping CredentialLookup
    ) {
        self.maximumReceiveLength = maximumReceiveLength
        self.connectTimeoutNanoseconds = max(1, connectTimeoutNanoseconds)
        self.tailnet = tailnet
        self.credential = credential
    }

    /// A bare route carries no key, so it cannot be sealed.
    public func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        throw CmxNetworkByteTransportError.authorizationIntentRequired
    }

    public func makeTransport(for request: CmxByteTransportRequest) throws -> any CmxByteTransport {
        let route = request.route
        try route.validate()
        guard route.kind == .lan else {
            throw CmxNetworkByteTransportError.unsupportedRouteKind(route.kind)
        }
        guard case let .hostPort(host, port) = route.endpoint else {
            throw CmxNetworkByteTransportError.unsupportedEndpoint(route.endpoint)
        }
        guard case let .localNetworkChannel(offer) = request.authorizationMode else {
            throw CmxNetworkByteTransportError.unsupportedAuthorizationMode(request.authorizationMode)
        }
        let direct = try CmxNetworkByteTransport(
            host: host,
            port: port,
            maximumReceiveLength: maximumReceiveLength,
            connectTimeoutNanoseconds: connectTimeoutNanoseconds
        )
        let inner: any CmxByteTransport = if let tailnet, CmxTailnetAddress.contains(host) {
            CmxTailnetOrDirectByteTransport(tailnet: tailnet, host: host, port: port, direct: direct)
        } else {
            direct
        }
        let macDeviceID = request.expectedPeerDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let credential = credential
        return CmxLocalChannelTransport.client(inner: inner) {
            if !macDeviceID.isEmpty, let stored = await credential(macDeviceID) {
                return (
                    .pairing(pairingID: stored.pairingID),
                    CmxLocalChannel.channelKey(pairingSecret: stored.secret)
                )
            }
            if let offer {
                return (.offer(codeID: offer.codeID), CmxLocalChannel.channelKey(offer: offer))
            }
            throw CmxLocalChannelError.unknownKey
        }
    }
}
