import Foundation
import CryptoKit

public enum AudioKeyError: LocalizedError, Equatable {
    case missing(meetingId: String)

    public var errorDescription: String? {
        "This recording can't be opened because its encryption key is not in this Mac's Keychain."
    }
}

/// Holds one AES-256 key for each meeting's audio. A key is created only for a new recording.
/// If the Keychain fails, this throws: audio encrypted with a key that was never saved is lost.
public final class AudioKeychainManager: @unchecked Sendable {
    public static let shared = AudioKeychainManager(
        storage: AppDataLocation.secretStorage(service: "com.sidebrief.audio.encryption")
    )

    private let storage: SecretStorage
    private let lock = NSLock()
    private var cache: [String: SymmetricKey] = [:]

    public init(storage: SecretStorage) {
        self.storage = storage
    }

    /// The key for a recording that is about to be written.
    public func getOrCreateKey(for meetingId: String) throws -> SymmetricKey {
        try lock.withLock {
            if let key = try storedKey(for: meetingId) { return key }
            let key = SymmetricKey(size: .bits256)
            try storage.write(key.withUnsafeBytes { Data($0) }, account: account(for: meetingId))
            cache[meetingId] = key
            return key
        }
    }

    /// The key for a recording that already exists. Throws instead of making a key that can't open it.
    public func existingKey(for meetingId: String) throws -> SymmetricKey {
        try lock.withLock {
            guard let key = try storedKey(for: meetingId) else {
                throw AudioKeyError.missing(meetingId: meetingId)
            }
            return key
        }
    }

    public func deleteKey(for meetingId: String) {
        lock.withLock {
            cache[meetingId] = nil
            try? storage.delete(account: account(for: meetingId))
        }
    }

    private func account(for meetingId: String) -> String {
        "meeting-\(meetingId)"
    }

    private func storedKey(for meetingId: String) throws -> SymmetricKey? {
        if let key = cache[meetingId] { return key }
        guard let data = try storage.read(account: account(for: meetingId)) else { return nil }
        let key = SymmetricKey(data: data)
        cache[meetingId] = key
        return key
    }
}
