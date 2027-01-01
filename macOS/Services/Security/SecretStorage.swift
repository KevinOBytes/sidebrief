import Foundation
import Security

public enum SecretStorageError: LocalizedError, Equatable {
    case keychain(operation: String, status: OSStatus)
    case unreadableItem(account: String)

    public var errorDescription: String? {
        switch self {
        case .keychain(let operation, let status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "The Mac Keychain could not \(operation) this item: \(reason) (\(status))."
        case .unreadableItem(let account):
            return "The Keychain item \(account) is damaged and can't be read."
        }
    }
}

/// Stores small secrets by account name. `read` returns nil only when the item does not exist;
/// every other failure throws, so a locked Keychain is never mistaken for a missing key.
public protocol SecretStorage: Sendable {
    func read(account: String) throws -> Data?
    func write(_ data: Data, account: String) throws
    func delete(account: String) throws
}

public struct KeychainSecretStorage: SecretStorage {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    private func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func read(account: String) throws -> Data? {
        var request = query(for: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                throw SecretStorageError.unreadableItem(account: account)
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw SecretStorageError.keychain(operation: "read", status: status)
        }
    }

    public func write(_ data: Data, account: String) throws {
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query(for: account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(for: account)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SecretStorageError.keychain(operation: "save", status: status)
        }
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStorageError.keychain(operation: "delete", status: status)
        }
    }
}

/// Keeps secrets in memory only. For tests and previews.
public final class InMemorySecretStorage: SecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var failure: SecretStorageError?

    public init() {}

    /// Makes every later call throw `error`, or work again when nil.
    public func setFailure(_ error: SecretStorageError?) {
        lock.withLock { failure = error }
    }

    public func read(account: String) throws -> Data? {
        try lock.withLock {
            if let failure { throw failure }
            return items[account]
        }
    }

    public func write(_ data: Data, account: String) throws {
        try lock.withLock {
            if let failure { throw failure }
            items[account] = data
        }
    }

    public func delete(account: String) throws {
        try lock.withLock {
            if let failure { throw failure }
            items[account] = nil
        }
    }
}
