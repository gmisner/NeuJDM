import Darwin
import Foundation

public struct Account: Equatable, Sendable {
    public let namespace: AccountNamespace
    public let settings: AccountSettings
}

public struct AccountSettings: Codable, Equatable, Sendable {
    public var displayName: String
    public var isEnabled: Bool

    fileprivate var hasDisplayName: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public enum AccountState: String, Sendable {
    case discoveryCache = "discovery-cache"
    case servicePolicies = "service-policies"
}

public enum AccountStorageError: Error, Equatable, Sendable {
    case unavailable(resource: String)
    case invalidDocument(resource: String)
    case unsupportedVersion(resource: String, version: Int)
    case notRegistered
    case disabled
    case emptyDisplayName
}

public struct AccountListing: Sendable {
    public let namespace: AccountNamespace
    public let result: Result<Account, AccountStorageError>
}

/// Synchronous storage shared by the app and the agent. Use the same local root in both.
public struct AccountRegistry: Sendable {
    private let directory: URL
    private static let accountFile = "account.json"

    public init(root: URL) {
        directory = root.appendingPathComponent("accounts", isDirectory: true)
    }

    /// Each registration allocates a fresh UUID, even if another account has the same display name.
    public func register(displayName: String, isEnabled: Bool = true) throws -> Account {
        let namespace = AccountNamespace(accountID: UUID())
        let settings = AccountSettings(displayName: displayName, isEnabled: isEnabled)
        guard settings.hasDisplayName else { throw AccountStorageError.emptyDisplayName }
        let staging = directory.appendingPathComponent(".register-\(namespace.directoryName)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        } catch {
            throw AccountStorageError.unavailable(resource: "accounts")
        }
        defer { try? FileManager.default.removeItem(at: staging) }

        guard let lock = try AccountFileLock(in: staging) else {
            throw AccountStorageError.unavailable(resource: "accounts")
        }
        defer { lock.release() }
        try Self.write(settings, named: Self.accountFile, in: staging, namespace: namespace)
        do {
            try FileManager.default.moveItem(at: staging, to: accountDirectory(namespace))
        } catch {
            throw AccountStorageError.unavailable(resource: "accounts")
        }
        return Account(namespace: namespace, settings: settings)
    }

    public func account(in namespace: AccountNamespace) throws(AccountStorageError) -> Account? {
        let folder = accountDirectory(namespace)
        guard let lock = try AccountFileLock(in: folder) else { return nil }
        defer { lock.release() }
        return try Self.readAccount(in: folder, namespace: namespace)
    }

    /// Each result is read independently. Registrations racing with a listing may appear on the next call.
    public func accounts() throws(AccountStorageError) -> [AccountListing] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw .unavailable(resource: "accounts")
        }

        var listings: [AccountListing] = []
        for name in names.sorted() {
            guard let namespace = AccountNamespace(accountID: name), namespace.directoryName == name else {
                continue
            }
            do {
                if let account = try account(in: namespace) {
                    listings.append(AccountListing(namespace: namespace, result: .success(account)))
                }
            } catch {
                listings.append(AccountListing(namespace: namespace, result: .failure(error)))
            }
        }
        return listings
    }

    /// The edit runs while the account lock is held. Keep it short and avoid calling back into the registry.
    @discardableResult
    public func updateAccount(
        in namespace: AccountNamespace,
        _ edit: (inout AccountSettings) throws -> Void
    ) throws -> Account {
        try withRegisteredAccount(namespace) { folder, account in
            var settings = account.settings
            try edit(&settings)
            guard settings.hasDisplayName else { throw AccountStorageError.emptyDisplayName }
            try Self.write(settings, named: Self.accountFile, in: folder, namespace: namespace)
            return Account(namespace: namespace, settings: settings)
        }
    }

    /// Returns nil for a missing document. A malformed or unsupported document throws.
    public func state<Value: Codable>(
        _ type: Value.Type,
        for state: AccountState,
        in namespace: AccountNamespace
    ) throws -> Value? {
        try withRegisteredAccount(namespace) { folder, account in
            guard account.settings.isEnabled else { throw AccountStorageError.disabled }
            return try Self.read(type, named: "\(state.rawValue).json", in: folder, namespace: namespace)
        }
    }

    /// The edit holds the account lock through the read and atomic replacement.
    /// Keep it short and avoid calling back into the registry.
    @discardableResult
    public func updateState<Value: Codable>(
        _ type: Value.Type,
        for state: AccountState,
        in namespace: AccountNamespace,
        _ edit: (Value?) throws -> Value
    ) throws -> Value {
        try withRegisteredAccount(namespace) { folder, account in
            guard account.settings.isEnabled else { throw AccountStorageError.disabled }
            let filename = "\(state.rawValue).json"
            let current = try Self.read(type, named: filename, in: folder, namespace: namespace)
            let updated = try edit(current)
            try Self.write(updated, named: filename, in: folder, namespace: namespace)
            return updated
        }
    }

    /// Explicitly discards a rebuildable cache, including one that cannot be decoded.
    public func clearDiscoveryCache(in namespace: AccountNamespace) throws {
        try withRegisteredAccount(namespace) { folder, _ in
            let filename = "\(AccountState.discoveryCache.rawValue).json"
            let path = folder.appendingPathComponent(filename).path
            if unlink(path) == -1 && errno != ENOENT {
                throw AccountStorageError.unavailable(resource: filename)
            }
        }
    }

    private func accountDirectory(_ namespace: AccountNamespace) -> URL {
        directory.appendingPathComponent(namespace.directoryName, isDirectory: true)
    }

    private func withRegisteredAccount<Value>(
        _ namespace: AccountNamespace,
        _ operation: (URL, Account) throws -> Value
    ) throws -> Value {
        let folder = accountDirectory(namespace)
        guard let lock = try AccountFileLock(in: folder) else { throw AccountStorageError.notRegistered }
        defer { lock.release() }
        let account = try Self.readAccount(in: folder, namespace: namespace)
        return try operation(folder, account)
    }

    private static func readAccount(
        in folder: URL, namespace: AccountNamespace
    ) throws(AccountStorageError) -> Account {
        guard let settings = try read(AccountSettings.self, named: accountFile, in: folder, namespace: namespace),
              settings.hasDisplayName else {
            throw .invalidDocument(resource: accountFile)
        }
        return Account(namespace: namespace, settings: settings)
    }

    private static func read<Value: Decodable>(
        _ type: Value.Type, named filename: String, in folder: URL, namespace: AccountNamespace
    ) throws(AccountStorageError) -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: folder.appendingPathComponent(filename))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw .unavailable(resource: filename)
        }

        let decoder = JSONDecoder()
        guard let metadata = try? decoder.decode(DocumentMetadata.self, from: data),
              metadata.header.namespace == namespace,
              metadata.header.filename == filename else {
            throw .invalidDocument(resource: filename)
        }
        guard metadata.header.version == 1 else {
            throw .unsupportedVersion(resource: filename, version: metadata.header.version)
        }
        guard let document = try? decoder.decode(Document<Value>.self, from: data) else {
            throw .invalidDocument(resource: filename)
        }
        return document.value
    }

    private static func write<Value: Encodable>(
        _ value: Value, named filename: String, in folder: URL, namespace: AccountNamespace
    ) throws(AccountStorageError) {
        do {
            let header = DocumentHeader(namespace: namespace, filename: filename, version: 1)
            let document = Document(header: header, value: value)
            let data = try JSONEncoder().encode(document)
            try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
        } catch {
            throw .unavailable(resource: filename)
        }
    }
}

private struct DocumentHeader: Codable {
    let namespace: AccountNamespace
    let filename: String
    let version: Int
}

private struct DocumentMetadata: Decodable {
    let header: DocumentHeader
}

private struct Document<Value> {
    let header: DocumentHeader
    let value: Value
}

extension Document: Encodable where Value: Encodable {}
extension Document: Decodable where Value: Decodable {}

private struct AccountFileLock {
    let descriptor: Int32

    init?(in folder: URL) throws(AccountStorageError) {
        let path = folder.appendingPathComponent(".lock").path
        // Keep this file in place so every process locks the same inode across JSON replacements.
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if descriptor == -1 && errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw .unavailable(resource: ".lock") }

        while flock(descriptor, LOCK_EX) == -1 {
            guard errno == EINTR else {
                close(descriptor)
                throw .unavailable(resource: ".lock")
            }
        }
        self.descriptor = descriptor
    }

    func release() {
        close(descriptor)
    }
}
