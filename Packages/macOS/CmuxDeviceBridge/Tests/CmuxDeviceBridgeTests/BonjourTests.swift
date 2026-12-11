import Foundation
import Testing
@testable import CmuxDeviceBridge

/// The record is announced on the interface whose address it names, not on a VM's bridge beside it.
@Test func theRecordIsAnnouncedOnTheInterfaceItsAddressIsOn() {
    func args(_ interfaces: [String: String]) -> [String] {
        DNSServiceProxy.arguments(
            instanceName: "6E44",
            serviceType: "_remotepairing._tcp",
            domain: "local",
            port: 49152,
            host: "rr-1.fleetbridge.local",
            ip: "192.168.1.2",
            txt: ["ver": "26"],
            interfaces: interfaces
        )
    }
    let record = ["-P", "6E44", "_remotepairing._tcp", "local", "49152", "rr-1.fleetbridge.local", "192.168.1.2", "ver=26"]
    #expect(args(["en1": "192.168.1.2", "bridge100": "198.19.249.3"]) == ["-i", "en1"] + record)
    #expect(args(["bridge100": "198.19.249.3"]) == record) // no interface holds it: as before
}

/// A record that stands in for another Mac goes out on the one interface that has the address, or not at all.
@Test func aStandInRecordIsNeverAnnouncedEverywhere() {
    func args(_ interfaces: [String: String]) -> [String]? {
        DNSServiceProxy.argumentsOnItsInterface(
            instanceName: "6E44",
            serviceType: "_remotepairing-pairable-host._tcp",
            domain: "local",
            port: 53050,
            host: "rr-1.fleetbridge.local",
            ip: "192.168.1.2",
            txt: ["ver": "26"],
            interfaces: interfaces
        )
    }
    #expect(args(["en1": "192.168.1.2", "bridge100": "198.19.249.3"])?.prefix(2) == ["-i", "en1"])
    #expect(args(["bridge100": "198.19.249.3"]) == nil && args([:]) == nil)
}

// MARK: - dns-sd -Z zone dump

@MainActor @Test func zoneDumpBecomesServices() {
    let c = BonjourCapture()
    c.ownedHosts = ["rr-1.fleetbridge.local"]
    for line in [
        "_remotepairing._tcp PTR 6E44._remotepairing._tcp",
        "6E44._remotepairing._tcp SRV 0 0 49152 my-iphone.local. ; Replace with unicast FQDN of target host",
        #"6E44._remotepairing._tcp TXT "identifier=AB" "authTag=k=v=w" "flag""#,
        "my-iphone.local. A 192.168.1.42",
        "_remotepairing._tcp PTR FAKE._remotepairing._tcp",
        "FAKE._remotepairing._tcp SRV 0 0 49152 rr-1.fleetbridge.local.", // our own record
    ] {
        c.parse(line: line)
    }
    let s = c.services["6E44._remotepairing._tcp"]
    #expect(s?.instanceName == "6E44" && s?.port == 49152 && s?.host == "my-iphone.local")
    #expect(s?.txt["authTag"] == "k=v=w" && s?.txt["flag"] == "" && s?.hostIPs == ["192.168.1.42"])
    #expect(c.services["FAKE._remotepairing._tcp"] == nil)
}

/// A host's address heard again makes none of its records newer: Add Device takes the newest.
@MainActor @Test func anAddressHeardAgainDoesntMakeARecordNewer() {
    let c = BonjourCapture()
    c.parse(line: "OLD._remotepairing._tcp SRV 0 0 49152 my-iphone.local.")
    let heard = c.services["OLD._remotepairing._tcp"]?.lastSeen
    Thread.sleep(forTimeInterval: 0.01)
    c.parse(line: "my-iphone.local. A 192.168.1.9")
    #expect(heard != nil && c.services["OLD._remotepairing._tcp"]?.lastSeen == heard)
    #expect(c.services["OLD._remotepairing._tcp"]?.hostIPs == ["192.168.1.9"])
}

@MainActor @Test func aFloodingPeerCantGrowTheTablesOrLockOutARealDevice() {
    let c = BonjourCapture()
    for i in 0 ..< 600 {
        c.parse(line: "I\(i)._remotepairing._tcp SRV 0 0 49152 h\(i).local.")
    }
    #expect(c.services.count == 500)
    c.parse(line: "REAL._remotepairing._tcp SRV 0 0 49152 my-iphone.local.") // arrives after the flood
    #expect(c.services["REAL._remotepairing._tcp"] != nil && c.services.count == 500)
}
