import SwiftUI

/// Every API key and token the app keeps. The raw value is the Keychain account name, and also
/// the UserDefaults key where earlier versions stored the value as plain text.
public enum CredentialAccount: String, CaseIterable, Sendable {
    case elevenLabs = "elevenlabs_api_key"
    case openRouter = "openrouter_api_key"
    case anthropic = "anthropic_api_key"
    case openAI = "openai_api_key"
    case groq = "groq_api_key"
    case customLLM = "custom_llm_api_key"
    case gitHub = "github_token"
    case googleDrive = "gdrive_api_key"
    case slack = "slack_bot_token"
    case honcho = "honcho_api_key"
    case server = "server_api_token"

    /// The name that a `.env` file uses for this value.
    var environmentName: String {
        switch self {
        case .elevenLabs: return "ELEVENLABS_API_KEY"
        case .openRouter: return "OPENROUTER_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .openAI: return "OPENAI_API_KEY"
        case .groq: return "GROQ_API_KEY"
        case .customLLM: return "CUSTOM_LLM_API_KEY"
        case .gitHub: return "GITHUB_TOKEN"
        case .googleDrive: return "GDRIVE_API_KEY"
        case .slack: return "SLACK_BOT_TOKEN"
        case .honcho: return "HONCHO_API_KEY"
        case .server: return "SIDEBRIEF_API_TOKEN"
        }
    }
}

@MainActor
public final class CredentialStore: ObservableObject {
    public static let shared = CredentialStore(
        storage: AppDataLocation.secretStorage(service: "com.sidebrief.credentials"),
        // Without live data there is nothing to migrate, and migrating would delete the originals.
        legacyDefaults: AppDataLocation.isLive ? UserDefaults.standard : nil
    )

    @Published private var values: [CredentialAccount: String] = [:]
    /// The latest Keychain failure in words for the user, or nil when the last operation worked.
    @Published public private(set) var errorMessage: String?

    private let storage: SecretStorage

    public init(storage: SecretStorage, legacyDefaults: UserDefaults?) {
        self.storage = storage
        for account in CredentialAccount.allCases {
            do {
                values[account] = try Self.load(account, from: storage, legacyDefaults: legacyDefaults)
            } catch {
                // Keep a plain-text value usable (and in place) when it could not be moved.
                values[account] = legacyDefaults?.string(forKey: account.rawValue)
                errorMessage = error.localizedDescription
            }
        }
    }

    public func value(for account: CredentialAccount) -> String {
        values[account] ?? ""
    }

    public func set(_ newValue: String, for account: CredentialAccount) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != value(for: account) else { return }
        values[account] = trimmed
        do {
            if trimmed.isEmpty {
                try storage.delete(account: account.rawValue)
            } else {
                try storage.write(Data(trimmed.utf8), account: account.rawValue)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Imports the keys this app knows from the text of a `.env` file the user picked.
    /// Returns the accounts that changed. Never replaces a key that is already set.
    @discardableResult
    public func importMissing(fromEnvironmentFile contents: String) -> [CredentialAccount] {
        let parsed = Self.parseEnvironmentFile(contents)
        return CredentialAccount.allCases.filter { account in
            guard value(for: account).isEmpty, let found = parsed[account] else { return false }
            set(found, for: account)
            return true
        }
    }

    nonisolated static func parseEnvironmentFile(_ contents: String) -> [CredentialAccount: String] {
        var result: [CredentialAccount: String] = [:]
        for line in contents.components(separatedBy: .newlines) {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("export ") { text = String(text.dropFirst(7)) }
            guard !text.hasPrefix("#"), let separator = text.firstIndex(of: "=") else { continue }

            let name = text[..<separator].trimmingCharacters(in: .whitespaces)
            var value = text[text.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
                value = String(value.dropFirst().dropLast())
            }
            guard !value.isEmpty,
                  let account = CredentialAccount.allCases.first(where: { $0.environmentName == name })
            else { continue }
            result[account] = value
        }
        return result
    }

    /// Reads one value, first moving a plain-text copy from an earlier version into `storage`.
    /// The plain-text copy is removed only after the stored value has been read back.
    private static func load(
        _ account: CredentialAccount,
        from storage: SecretStorage,
        legacyDefaults: UserDefaults?
    ) throws -> String? {
        var stored = try storage.read(account: account.rawValue)
        guard let legacyDefaults, let legacy = legacyDefaults.string(forKey: account.rawValue) else {
            return stored.map { String(decoding: $0, as: UTF8.self) }
        }

        let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
        if stored == nil, !trimmed.isEmpty {
            try storage.write(Data(trimmed.utf8), account: account.rawValue)
            stored = try storage.read(account: account.rawValue)
            guard stored == Data(trimmed.utf8) else {
                throw SecretStorageError.unreadableItem(account: account.rawValue)
            }
        }
        legacyDefaults.removeObject(forKey: account.rawValue)
        return stored.map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Reads and writes one Keychain-backed credential from a view, in the way `@AppStorage` does.
@MainActor
@propertyWrapper
public struct Credential: DynamicProperty {
    @ObservedObject private var store = CredentialStore.shared
    private let account: CredentialAccount

    public init(_ account: CredentialAccount) {
        self.account = account
    }

    public var wrappedValue: String {
        get { store.value(for: account) }
        nonmutating set { store.set(newValue, for: account) }
    }

    public var projectedValue: Binding<String> {
        let store = store
        let account = account
        return Binding(
            get: { store.value(for: account) },
            set: { store.set($0, for: account) }
        )
    }
}
