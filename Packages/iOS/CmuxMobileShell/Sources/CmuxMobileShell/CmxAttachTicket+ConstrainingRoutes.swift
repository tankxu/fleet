internal import CMUXMobileCore

extension CmxAttachTicket {
    func constrainingRoutes(
        to routes: [CmxAttachRoute],
        fallbackDisplayName: String
    ) throws -> CmxAttachTicket {
        try replacing(
            macDisplayName: macDisplayName ?? fallbackDisplayName,
            routes: routes
        )
    }
}
