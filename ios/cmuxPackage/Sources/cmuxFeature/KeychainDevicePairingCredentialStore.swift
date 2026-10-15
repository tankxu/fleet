import CMUXMobileCore
import CmuxMobileRPC
import CryptoKit
import Foundation
import Security

/// Keychain-backed device-pairing credentials, one generic-password item per
/// paired Mac (account = the Mac's device id).
///
/// Items are `AfterFirstUnlockThisDeviceOnly` and never synchronized: a
/// pairing belongs to this physical device, so it must not follow an iCloud
/// Keychain restore onto another phone.
public struct KeychainDevicePairingCredentialStore: CmxDevicePairingCredentialStoring {
    private struct Item: Codable {
        let pairingID: String
        let secret: String
    }

    private let service: String

    /// - Parameter service: The Keychain service name; defaults to one scoped
    ///   by bundle id so tagged dev builds never read each other's pairings.
    public init(service: String = "fleet.device-pairing.\(Bundle.main.bundleIdentifier ?? "app")") {
        self.service = service
    }

    public func credential(forMacDeviceID macDeviceID: String) async -> CmxDevicePairingCredential? {
        var query = baseQuery(macDeviceID: macDeviceID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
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
        SecItemDelete(baseQuery(macDeviceID: credential.macDeviceID) as CFDictionary)
        var attributes = baseQuery(macDeviceID: credential.macDeviceID)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    public func removeCredential(forMacDeviceID macDeviceID: String) async {
        SecItemDelete(baseQuery(macDeviceID: macDeviceID) as CFDictionary)
    }

    private func baseQuery(macDeviceID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: macDeviceID,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
