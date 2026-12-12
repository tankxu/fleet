#if DEBUG && targetEnvironment(simulator)
import CMUXMobileCore
import CmuxMobileRPC
import CryptoKit
import Foundation

/// Device-pairing credentials for unsigned Simulator dev builds.
///
/// `ios/scripts/reload.sh` builds the Simulator app with code signing off, and
/// an unsigned app cannot write the Keychain (errSecMissingEntitlement), so a
/// pairing made by `mobile-dev-launch.sh` would enroll on the Mac and then fail
/// every signed request. A Simulator has no device secrets worth protecting,
/// so DEBUG Simulator builds keep the pairing in UserDefaults instead. Device
/// and release builds always use ``KeychainDevicePairingCredentialStore``.
public struct SimulatorDevicePairingCredentialStore: CmxDevicePairingCredentialStoring {
    private struct Item: Codable {
        let pairingID: String
        let secret: String
    }

    private let keyPrefix = "fleet.simulator.device-pairing."

    public init() {}

    public func credential(forMacDeviceID macDeviceID: String) async -> CmxDevicePairingCredential? {
        guard let data = UserDefaults.standard.data(forKey: keyPrefix + macDeviceID),
              let item = try? JSONDecoder().decode(Item.self, from: data),
              let secret = CmxBase64URL().decode(item.secret),
              secret.count == 32 else { return nil }
        return CmxDevicePairingCredential(
            pairingID: item.pairingID,
            macDeviceID: macDeviceID,
            secret: SymmetricKey(data: secret)
        )
    }

    public func save(_ credential: CmxDevicePairingCredential) async throws {
        let data = try JSONEncoder().encode(
            Item(pairingID: credential.pairingID, secret: CmxBase64URL().encode(credential.secretData))
        )
        UserDefaults.standard.set(data, forKey: keyPrefix + credential.macDeviceID)
    }

    public func removeCredential(forMacDeviceID macDeviceID: String) async {
        UserDefaults.standard.removeObject(forKey: keyPrefix + macDeviceID)
    }
}
#endif
