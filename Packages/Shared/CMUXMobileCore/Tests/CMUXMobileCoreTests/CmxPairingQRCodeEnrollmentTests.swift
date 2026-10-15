import Foundation
import Testing
@testable import CMUXMobileCore

/// Coverage for the v4 Fleet pairing grammar: v2 routes plus a one-time
/// device-pairing offer, with no Stack user id.
@Suite struct CmxPairingQRCodeEnrollmentTests {
    private let key = Data((0..<32).map(UInt8.init))

    private func components(_ url: String) throws -> URLComponents {
        let parsed = try #require(URL(string: url))
        return try #require(URLComponents(url: parsed, resolvingAgainstBaseURL: false))
    }

    private func enrollmentTicket(macUserID: String? = nil) throws -> CmxAttachTicket {
        try CmxAttachTicket(
            workspaceID: "",
            terminalID: nil,
            macDeviceID: "mac-device-uuid",
            macDisplayName: "Studio",
            macUserID: macUserID,
            macPairingCompatibilityVersion: 2,
            macAppVersion: "0.1.2",
            routes: [
                try CmxAttachRoute(
                    id: "tailscale",
                    kind: .tailscale,
                    endpoint: .hostPort(host: "100.64.0.5", port: 58465),
                    priority: 10
                ),
            ],
            pairingEnrollment: try CmxPairingEnrollmentOffer(codeID: "c0de", key: key)
        )
    }

    @Test func roundTripsOfferAndRoutes() throws {
        let ticket = try enrollmentTicket(macUserID: "stack-user-must-not-leak")
        let url = try #require(
            CmxPairingQRCode().encode(ticket, routeDisclosureMode: .legacyPrivateNetworkCompatibility)
        )
        #expect(url.hasPrefix("\(CmxPairingURLScheme.current)://attach?v=4&c=c0de&k="))
        #expect(!url.contains("ub="))

        let decoded = try CmxPairingQRCode().decode(try components(url))
        #expect(decoded.pairingEnrollment == ticket.pairingEnrollment)
        #expect(decoded.routes == ticket.routes)
        #expect(decoded.macPairingCompatibilityVersion == 2)
        #expect(decoded.macAppVersion == "0.1.2")
        #expect(decoded.macUserID == nil)
    }

    @Test func offerIsNeverEncodedIntoTheTicketJSON() throws {
        let data = try JSONEncoder().encode(try enrollmentTicket())
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("c0de"))
        #expect(!json.contains(CmxBase64URL().encode(key)))
    }

    @Test(arguments: [
        "fleet-ios://attach?v=4&r=100.64.0.5:58465",
        "fleet-ios://attach?v=4&c=c0de&r=100.64.0.5:58465",
        "fleet-ios://attach?v=4&c=c0de&k=AAAA&r=100.64.0.5:58465",
        "fleet-ios://attach?v=4&c=bad%0Acode&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&r=100.64.0.5:58465",
        "fleet-ios://attach?v=4&c=c0de&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&ub=u&r=100.64.0.5:58465",
        "fleet-ios://attach?v=4&c=c0de&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
    ])
    func rejectsMalformedOffers(_ url: String) throws {
        #expect(throws: (any Error).self) {
            try CmxPairingQRCode().decode(try components(url))
        }
    }

    @Test func cmuxSchemesAreNotFleetPairingSchemes() {
        #expect(!CmxPairingURLScheme.isPairingScheme("cmux-ios"))
        #expect(!CmxPairingURLScheme.isPairingScheme("cmux-ios-dev"))
        #expect(CmxPairingURLScheme.isPairingScheme("fleet-ios"))
        #expect(CmxPairingURLScheme.isPairingScheme("fleet-ios-dev"))
    }
}
