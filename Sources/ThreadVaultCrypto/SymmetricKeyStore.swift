import CryptoKit
import Foundation
import Security

/// Stores the AES-256 master key. Production uses Keychain; tests use memory.
public protocol SymmetricKeyStore: Sendable {
    func loadOrCreateKey() throws -> SymmetricKey
    func deleteKey() throws
}

/// Ephemeral key for unit tests — never touches the Keychain.
public struct InMemorySymmetricKeyStore: SymmetricKeyStore {
    private let key: SymmetricKey

    public init(key: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.key = key
    }

    public init(rawKeyData data: Data) throws {
        guard data.count == 32 else {
            throw CryptoError.invalidKeyLength(data.count)
        }
        self.key = SymmetricKey(data: data)
    }

    public func loadOrCreateKey() throws -> SymmetricKey { key }

    public func deleteKey() throws {}
}

/// Generic password item holding a 32-byte AES key.
public struct KeychainSymmetricKeyStore: SymmetricKeyStore {
    public var service: String
    public var account: String
    public var accessGroup: String?

    public init(
        service: String = "local.threadvault.crypto",
        account: String = "master-key-aes-256",
        accessGroup: String? = nil
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    public func loadOrCreateKey() throws -> SymmetricKey {
        if let existing = try load() {
            return existing
        }
        let key = SymmetricKey(size: .bits256)
        try save(key)
        return key
    }

    public func deleteKey() throws {
        var query: [String: Any] = baseQuery()
        query[kSecReturnData as String] = nil
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CryptoError.keychainFailed(status)
        }
    }

    private func load() throws -> SymmetricKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw CryptoError.keychainFailed(status)
        }
        guard let data = item as? Data else {
            throw CryptoError.keyMissing
        }
        guard data.count == 32 else {
            throw CryptoError.invalidKeyLength(data.count)
        }
        return SymmetricKey(data: data)
    }

    private func save(_ key: SymmetricKey) throws {
        let data = Data(key.withUnsafeBytes { Data($0) })
        var query = baseQuery()
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, update as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw CryptoError.keychainFailed(updateStatus)
            }
            return
        }
        guard status == errSecSuccess else {
            throw CryptoError.keychainFailed(status)
        }
    }

    private func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}
