import Foundation
import Testing
@testable import CmuxDeviceBridge

private func device(_ name: String, udid: String? = nil) -> DeviceBridgeDevice {
    DeviceBridgeDevice(id: UUID(), name: name, udid: udid, kind: "iPhone", address: "100.64.0.1", meshName: "phone",
                       remotePairingPort: 49152, state: .off, network: nil, detail: "", wanted: false, tunnelPorts: [])
}

@Suite struct FleetDeviceResolveTests {
    let air = device("Tanks Air", udid: "00008150-000255EC0E84401C")
    let pad = device("iPad Pro", udid: "00008027-001125182622002E")
    let pad2 = device("iPad mini", udid: "00008101-000A1B2C3D4E5F60")

    @Test func exactNameAnyCase() throws {
        #expect(try DeviceBridgeDevice.resolve("tanks air", in: [air, pad]).get() == air)
    }

    @Test func uniquePrefix() throws {
        #expect(try DeviceBridgeDevice.resolve("tan", in: [air, pad]).get() == air)
    }

    @Test func ambiguousPrefixListsTheCandidates() {
        let result = DeviceBridgeDevice.resolve("ipad", in: [air, pad, pad2])
        #expect(result == .failure(.ambiguous("ipad", ["iPad Pro", "iPad mini"])))
    }

    @Test func exactNameWinsOverPrefix() throws {
        let short = device("iPad")
        #expect(try DeviceBridgeDevice.resolve("ipad", in: [pad, short]).get() == short)
    }

    @Test func udidPrefixOfSixOrMore() throws {
        #expect(try DeviceBridgeDevice.resolve("00008150", in: [air, pad]).get() == air)
        #expect(DeviceBridgeDevice.resolve("0000", in: [air, pad]) == .failure(.notFound("0000")))
    }

    @Test func idResolves() throws {
        #expect(try DeviceBridgeDevice.resolve(pad.id.uuidString, in: [air, pad]).get() == pad)
    }

    @Test func emptyHandleNamesTheOnlyDevice() throws {
        #expect(try DeviceBridgeDevice.resolve("", in: [air]).get() == air)
        #expect(DeviceBridgeDevice.resolve("", in: []) == .failure(.noDevices))
        #expect(DeviceBridgeDevice.resolve(" ", in: [air, pad]) == .failure(.ambiguous("", ["Tanks Air", "iPad Pro"])))
    }
}

@Suite struct FleetDeviceStateTests {
    @Test func everyBridgeStatusMapsToTheSameKey() {
        for status in BridgeStatus.allCases {
            #expect(DeviceBridgeState(status).rawValue == status.rawValue)
        }
    }

    @Test func onlyReadyAndLocalAreReachable() {
        #expect(DeviceBridgeState.allCases.filter(\.reachable) == [.ready, .local])
    }

    @Test func nameRules() {
        #expect(DeviceName.problem("Tanks Air") == nil)
        #expect(DeviceName.problem("  ") != nil)
        #expect(DeviceName.problem("-x") != nil)
        #expect(DeviceName.problem("a\nb") != nil)
        #expect(DeviceName.problem(String(repeating: "x", count: 61)) != nil)
    }

    @Test func checksDropTheFixWhenTheyPass() {
        #expect(DeviceBridgeCheck(scope: "mac", result: .ok, message: "fine", fix: "do this").fix == nil)
        #expect(DeviceBridgeCheck(scope: "mac", result: .fail, message: "broken", fix: "do this").fix == "do this")
    }

    @Test func standInHostsAreRecognizedAsOurs() {
        let ps = """
          501     1 /usr/bin/dns-sd -i en0 -P X _remotepairing._tcp local 49152 fb-1234abcd.fleetbridge.local 192.168.1.2
          502     1 /usr/bin/dns-sd -P Y _remotepairing._tcp local 49152 other.local 192.168.1.2
          503   400 /usr/bin/dns-sd -i en0 -P Z _remotepairing._tcp local 49152 fb-99999999.fleetbridge.local 192.168.1.2
        """
        #expect(DNSServiceProxy.orphans(fromPS: ps) == [501])
    }
}
