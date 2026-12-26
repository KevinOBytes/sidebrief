import Testing
import Foundation
import CryptoKit
@testable import SidebriefCore

@MainActor
@Suite("Credential Storage Tests")
struct CredentialTests {
    private let lockedKeychain = SecretStorageError.keychain(operation: "read", status: -25308)

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "sidebrief-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test("A plain-text key moves to secure storage and leaves UserDefaults")
    func migratesLegacyKey() throws {
        try withDefaults { defaults in
            defaults.set(" legacy-value\n", forKey: "openrouter_api_key")
            let storage = InMemorySecretStorage()

            let store = CredentialStore(storage: storage, legacyDefaults: defaults)

            #expect(store.value(for: .openRouter) == "legacy-value")
            let stored1 = try storage.read(account: "openrouter_api_key")
            #expect(stored1 == Data("legacy-value".utf8))
            #expect(defaults.string(forKey: "openrouter_api_key") == nil)
        }
    }

    @Test("A stored key wins over an old plain-text copy")
    func storedKeyWins() throws {
        try withDefaults { defaults in
            defaults.set("old", forKey: "openai_api_key")
            let storage = InMemorySecretStorage()
            try storage.write(Data("current".utf8), account: "openai_api_key")

            let store = CredentialStore(storage: storage, legacyDefaults: defaults)

            #expect(store.value(for: .openAI) == "current")
            #expect(defaults.string(forKey: "openai_api_key") == nil)
        }
    }

    @Test("A failed migration keeps the plain-text key and reports the error")
    func failedMigrationKeepsKey() throws {
        try withDefaults { defaults in
            defaults.set("only-copy", forKey: "elevenlabs_api_key")
            let storage = InMemorySecretStorage()
            storage.setFailure(lockedKeychain)

            let store = CredentialStore(storage: storage, legacyDefaults: defaults)

            #expect(store.value(for: .elevenLabs) == "only-copy")
            #expect(defaults.string(forKey: "elevenlabs_api_key") == "only-copy")
            #expect(store.errorMessage != nil)
        }
    }

    @Test("Clearing a key deletes it from secure storage")
    func clearingDeletes() throws {
        try withDefaults { defaults in
            let storage = InMemorySecretStorage()
            let store = CredentialStore(storage: storage, legacyDefaults: defaults)

            store.set("value", for: .slack)
            let stored2 = try storage.read(account: "slack_bot_token")
            #expect(stored2 != nil)
            store.set("", for: .slack)
            let stored3 = try storage.read(account: "slack_bot_token")
            #expect(stored3 == nil)
        }
    }

    @Test("A .env import fills empty keys only")
    func importsEnvironmentFile() throws {
        try withDefaults { defaults in
            let store = CredentialStore(storage: InMemorySecretStorage(), legacyDefaults: defaults)
            store.set("mine", for: .openRouter)

            let imported = store.importMissing(fromEnvironmentFile: """
            # ANTHROPIC_API_KEY=commented-out
            export ELEVENLABS_API_KEY="quoted=value"
            OPENROUTER_API_KEY=other
            OPENAI_API_KEY=
            UNRELATED=ignored
            """)

            #expect(imported == [.elevenLabs])
            #expect(store.value(for: .elevenLabs) == "quoted=value")
            #expect(store.value(for: .openRouter) == "mine")
            #expect(store.value(for: .anthropic).isEmpty)
        }
    }

    @Test("Audio keys are never invented for existing recordings or when storage fails")
    func audioKeysFailClosed() throws {
        let storage = InMemorySecretStorage()
        let manager = AudioKeychainManager(storage: storage)

        #expect(throws: AudioKeyError.missing(meetingId: "m1")) { try manager.existingKey(for: "m1") }

        let created = try manager.getOrCreateKey(for: "m1")
        let reopened = try AudioKeychainManager(storage: storage).existingKey(for: "m1")
        #expect(created == reopened)

        storage.setFailure(lockedKeychain)
        #expect(throws: lockedKeychain) { try manager.getOrCreateKey(for: "m2") }
        storage.setFailure(nil)
        let stored4 = try storage.read(account: "meeting-m2")
        #expect(stored4 == nil)
    }
}
