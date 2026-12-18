import Foundation
import Security

/// ``TwinOwnerTokenStoring`` in the login keychain: generic password,
/// service `fleet.twin.<id>` (see ``TwinAdminLocation``), account `fleet-admin`,
/// accessible only when unlocked on this device, not synchronized.
public struct KeychainTwinOwnerTokenStore: TwinOwnerTokenStoring {
    /// The account name.
    public let account: String

    /// Creates the store.
    public init(account: String = TwinAdminLocation.keychainAccount) {
        self.account = account
    }

    public func token(service: String) throws -> TwinSecret? {
        var query = baseQuery(service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw TwinKeychainError(status: status) }
        guard var data = item as? Data else { return nil }
        defer { data.resetBytes(in: 0..<data.count) }
        return String(data: data, encoding: .utf8).map(TwinSecret.init)
    }

    public func save(_ token: TwinSecret, service: String) throws {
        var data = token.utf8Data()
        defer { data.resetBytes(in: 0..<data.count) }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(service: service) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw TwinKeychainError(status: status) }
        var add = baseQuery(service: service)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrLabel as String] = "Fleet twin owner token (\(service))"
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw TwinKeychainError(status: addStatus) }
    }

    public func delete(service: String) throws {
        let status = SecItemDelete(baseQuery(service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TwinKeychainError(status: status) }
    }

    private func baseQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }
}

/// A keychain call failed.
public struct TwinKeychainError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The `OSStatus`.
    public let status: OSStatus

    public var description: String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
    }
}
