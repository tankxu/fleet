public import Foundation

extension CmxAttachTicket {
    /// A copy with some fields replaced and everything else kept, including
    /// the in-memory ``pairingEnrollment`` offer and ``localNetworkEndpoints``.
    ///
    /// Use this instead of calling the memberwise initializer field by field:
    /// a v4 pairing QR names no Mac device id, so the phone adopts the id the
    /// Mac reports and narrows routes, and a rebuilt ticket that dropped the
    /// offer could never enroll.
    /// - Parameters:
    ///   - macDeviceID: The replacement device id, or `nil` to keep it.
    ///   - macDisplayName: The replacement display name, or `nil` to keep it.
    ///   - routes: The replacement routes, or `nil` to keep them.
    /// - Throws: ``CmxAttachTicketError`` when the copy is not valid.
    public func replacing(
        macDeviceID: String? = nil,
        macDisplayName: String? = nil,
        routes: [CmxAttachRoute]? = nil
    ) throws -> CmxAttachTicket {
        try CmxAttachTicket(
            version: version,
            workspaceID: workspaceID,
            terminalID: terminalID,
            macDeviceID: macDeviceID ?? self.macDeviceID,
            macDisplayName: macDisplayName ?? self.macDisplayName,
            macUserEmail: macUserEmail,
            macUserID: macUserID,
            macPairingCompatibilityVersion: macPairingCompatibilityVersion,
            macAppVersion: macAppVersion,
            macAppBuild: macAppBuild,
            routes: routes ?? self.routes,
            expiresAt: expiresAt,
            authToken: authToken,
            pairingEnrollment: pairingEnrollment,
            localNetworkEndpoints: localNetworkEndpoints
        )
    }
}
