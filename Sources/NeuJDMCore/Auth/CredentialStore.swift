import Foundation
import Security

public protocol CredentialStore: Sendable {
    func save(_ credential: Credential, for account: AccountNamespace) throws(AuthError)
    /// Returns `nil` when the account has no stored credential.
    func credential(for account: AccountNamespace) throws(AuthError) -> Credential?
    /// Succeeds when there is nothing to delete.
    func deleteCredential(for account: AccountNamespace) throws(AuthError)
}

/// The four Keychain calls, so tests can run without a real Keychain.
protocol KeychainClient: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?)
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemKeychain: KeychainClient {
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// One generic-password item per account UUID. Items never sync and never leave this Mac.
public struct KeychainCredentialStore: CredentialStore {
    public static let defaultService = "com.neujdm.credential"

    private let service: String
    private let accessGroup: String?
    private let useDataProtectionKeychain: Bool
    private let keychain: any KeychainClient

    /// - Parameters:
    ///   - accessGroup: set once the app and agent are signed with a shared group.
    ///   - useDataProtectionKeychain: needs a signed binary with a keychain
    ///     entitlement. Unsigned builds get `errSecMissingEntitlement`; there is
    ///     no automatic fallback to the file-based keychain.
    public init(
        service: String = KeychainCredentialStore.defaultService,
        accessGroup: String? = nil,
        useDataProtectionKeychain: Bool = true
    ) {
        self.init(
            service: service,
            accessGroup: accessGroup,
            useDataProtectionKeychain: useDataProtectionKeychain,
            keychain: SystemKeychain()
        )
    }

    init(service: String, accessGroup: String?, useDataProtectionKeychain: Bool, keychain: any KeychainClient) {
        self.service = service
        self.accessGroup = accessGroup
        self.useDataProtectionKeychain = useDataProtectionKeychain
        self.keychain = keychain
    }

    private struct Item: Codable {
        let username: String
        let passwordHash: String
    }

    private func query(for account: AccountNamespace) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.directoryName,
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
        }
        return query
    }

    public func save(_ credential: Credential, for account: AccountNamespace) throws(AuthError) {
        let item = Item(username: credential.username, passwordHash: credential.passwordHash)
        guard let data = try? JSONEncoder().encode(item) else { throw .keychain(errSecParam) }

        var values: [String: Any] = [kSecValueData as String: data]
        if useDataProtectionKeychain {
            // The background agent needs it while the screen is locked.
            values[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }

        let query = query(for: account)
        var status = keychain.update(query, values)
        if status == errSecItemNotFound {
            status = keychain.add(query.merging(values) { $1 })
            // Another process added it in between.
            if status == errSecDuplicateItem {
                status = keychain.update(query, values)
            }
        }
        guard status == errSecSuccess else { throw .keychain(status) }
    }

    public func credential(for account: AccountNamespace) throws(AuthError) -> Credential? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, data) = keychain.copyMatching(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .keychain(status) }
        guard let data, let item = try? JSONDecoder().decode(Item.self, from: data) else {
            throw .keychain(errSecDecode)
        }
        return Credential(username: item.username, passwordHash: item.passwordHash)
    }

    public func deleteCredential(for account: AccountNamespace) throws(AuthError) {
        let status = keychain.delete(query(for: account))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
    }
}
