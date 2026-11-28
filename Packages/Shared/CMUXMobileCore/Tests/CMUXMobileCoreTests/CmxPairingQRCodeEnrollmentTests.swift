import CryptoKit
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
        // The Tailscale route, then its sealed twin for phones without a
        // Tailscale grant.
        #expect(decoded.routes == [
            ticket.routes[0],
            try CmxAttachRoute(
                id: "lan_tailscale",
                kind: .lan,
                endpoint: .hostPort(host: "100.64.0.5", port: 58465),
                priority: 10
            ),
        ])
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

    @Test func carriesLocalNetworkEndpointsAlongsideTailscale() throws {
        let base = try enrollmentTicket()
        let ticket = try CmxAttachTicket(
            workspaceID: "", terminalID: nil, macDeviceID: "m", macDisplayName: nil,
            routes: base.routes,
            pairingEnrollment: base.pairingEnrollment,
            localNetworkEndpoints: [
                CmxManualPairingEntry(host: "192.168.1.20", port: 58465),
                CmxManualPairingEntry(host: "127.0.0.1", port: 58465),
            ]
        )
        let url = try #require(
            CmxPairingQRCode().encode(ticket, routeDisclosureMode: .legacyPrivateNetworkCompatibility)
        )
        #expect(url.contains("&r=100.64.0.5:58465"))
        #expect(url.contains("&l=192.168.1.20:58465"))
        #expect(!url.contains("127.0.0.1"))
        let decoded = try CmxPairingQRCode().decode(try components(url))
        // Tailscale first, then the LAN address as a dialable local route.
        #expect(Array(decoded.routes.prefix(base.routes.count)) == base.routes)
        let lan = try #require(decoded.routes.last)
        #expect(lan.kind == .lan)
        #expect(lan.endpoint == .hostPort(host: "192.168.1.20", port: 58465))
        #expect(lan.priority > (base.routes.map(\.priority).max() ?? 0))
        #expect(decoded.localNetworkEndpoints == [CmxManualPairingEntry(host: "192.168.1.20", port: 58465)])
    }

    @Test func pairsWithoutTailscaleUsingOnlyLocalEndpoints() throws {
        // A Mac without Tailscale can still pair a LAN or WireGuard device.
        let ticket = try CmxAttachTicket(
            workspaceID: "", terminalID: nil, macDeviceID: "m", macDisplayName: nil,
            routes: [],
            pairingEnrollment: try CmxPairingEnrollmentOffer(codeID: "c0de", key: key),
            localNetworkEndpoints: [CmxManualPairingEntry(host: "10.0.0.2", port: 58465)]
        )
        let url = try #require(
            CmxPairingQRCode().encode(ticket, routeDisclosureMode: .legacyPrivateNetworkCompatibility)
        )
        #expect(!url.contains("r="))
        let decoded = try CmxPairingQRCode().decode(try components(url))
        #expect(decoded.routes.map(\.kind) == [.lan])
        #expect(decoded.routes.first?.endpoint == .hostPort(host: "10.0.0.2", port: 58465))
        #expect(decoded.localNetworkEndpoints.map(\.host) == ["10.0.0.2"])
    }

    @Test func ticketWithoutOfferStillNeedsARoute() {
        #expect(throws: CmxAttachTicketError.noRoutes) {
            try CmxAttachTicket(
                workspaceID: "", terminalID: nil, macDeviceID: "m", macDisplayName: nil,
                routes: [],
                localNetworkEndpoints: [CmxManualPairingEntry(host: "10.0.0.2", port: 58465)]
            )
        }
    }

    @Test func authenticatedDisclosureKeepsTheOfferAndLocalEndpoints() throws {
        // The Mac runs every minted ticket through this disclosure before
        // encoding the QR; dropping the offer here silently downgraded the
        // pairing code to a grammar that cannot enroll.
        let base = try enrollmentTicket()
        let ticket = try CmxAttachTicket(
            workspaceID: "", terminalID: nil, macDeviceID: "m", macDisplayName: nil,
            routes: base.routes,
            pairingEnrollment: base.pairingEnrollment,
            localNetworkEndpoints: [CmxManualPairingEntry(host: "192.168.1.20", port: 58465)]
        )
        let disclosed = try ticket.authenticatedDisclosure(at: Date())
        #expect(disclosed.pairingEnrollment == ticket.pairingEnrollment)
        #expect(disclosed.localNetworkEndpoints == ticket.localNetworkEndpoints)
    }

    /// A v4 QR names no Mac id; the phone adopts the id the Mac reports. The
    /// adopted ticket must keep the offer, or the phone can never enroll and
    /// every request reaches the Mac unsigned.
    @Test func adoptingTheReportedMacIDKeepsTheOffer() throws {
        let url = "fleet-ios://attach?v=4&c=c0de&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
            + "&r=100.64.0.5:58465&l=192.168.1.20:58465"
        let scanned = try CmxPairingQRCode().decode(try components(url))
        #expect(scanned.macDeviceID.isEmpty)

        let adopted = try scanned.replacing(macDeviceID: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
        #expect(adopted.macDeviceID == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
        #expect(adopted.pairingEnrollment == scanned.pairingEnrollment)
        #expect(adopted.localNetworkEndpoints == scanned.localNetworkEndpoints)
        #expect(adopted.routes == scanned.routes)
    }

    @Test func credentialMacIDMatchesTheTicketsCanonicalID() {
        let credential = CmxDevicePairingCredential(
            pairingID: "p",
            macDeviceID: "6F9619FF-8B86-D011-B42D-00C04FC964FF",
            secret: .init(size: .bits256)
        )
        #expect(credential.macDeviceID == cmxCanonicalDeviceID("6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    }
}
