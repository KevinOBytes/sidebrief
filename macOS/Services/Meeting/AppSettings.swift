import Foundation

/// A language the app can translate into or listen for.
public struct LanguageChoice: Identifiable, Hashable, Sendable {
    /// The two-letter code that the transcription services use.
    public let id: String
    public let name: String

    public static let all = [
        ("ar", "Arabic"), ("zh", "Chinese"), ("cs", "Czech"), ("da", "Danish"), ("nl", "Dutch"), ("en", "English"),
        ("fi", "Finnish"), ("fr", "French"), ("de", "German"), ("el", "Greek"), ("he", "Hebrew"), ("hi", "Hindi"),
        ("hu", "Hungarian"), ("id", "Indonesian"), ("it", "Italian"), ("ja", "Japanese"), ("ko", "Korean"),
        ("no", "Norwegian"), ("pl", "Polish"), ("pt", "Portuguese"), ("ro", "Romanian"), ("ru", "Russian"),
        ("es", "Spanish"), ("sv", "Swedish"), ("tr", "Turkish"), ("uk", "Ukrainian"), ("vi", "Vietnamese")
    ].map { LanguageChoice(id: $0.0, name: $0.1) }

    public static func name(for id: String) -> String {
        all.first { $0.id == id }?.name ?? id
    }
}

/// The names under which settings are saved. Views read them with `@AppStorage`.
public enum SettingsKey {
    public static let userName = "user_name"
    public static let profileRole = "profile_role"
    public static let profileOrganization = "profile_organization"
    public static let profileWork = "profile_work"
    public static let profileFocus = "profile_focus"
    public static let profileOther = "profile_other"
    public static let opensPanel = "opens_panel_when_recording"
    public static let settingsTab = "settings_tab"
    public static let transcription = "selected_stt_provider"
    public static let spokenLanguage = "spoken_language"
    public static let assistantProvider = "selected_llm_provider"
    public static let customEndpoint = "custom_llm_url"
    public static let suggestionInterval = "suggestion_interval_seconds"
    public static let translatesUnfinished = "translates_unfinished"
    public static let summarizesAutomatically = "summarizes_automatically"
    public static let monthlyLimit = "monthly_limit_usd"
    public static let microphone = "microphone_id"
    public static let checksForUpdates = "checks_for_updates"
    public static let isTranslating = "live_translation_enabled"
    public static let translationLanguage = "live_translation_language"
    public static let backendAddress = "backend_api_url"
    /// A new name since 1.1, so that people who used an earlier version also see the new setup once.
    public static let hasCompletedOnboarding = "has_completed_setup_1_1"

    public static func liveModel(_ provider: LLMProviderType) -> String { "live_model_\(provider.rawValue)" }
    public static func automaticModel(_ provider: LLMProviderType) -> String { "automatic_model_\(provider.rawValue)" }
    public static func summaryModel(_ provider: LLMProviderType) -> String { "summary_model_\(provider.rawValue)" }
}

/// The settings that a meeting needs, read when it starts and again when they change.
public struct AppSettings: Sendable, Equatable {
    public var userName: String
    public var profile: UserProfile
    public var transcription: STTProviderType
    /// Nil means the service detects the language.
    public var spokenLanguage: String?
    public var assistantProvider: LLMProviderType
    public var customEndpoint: String
    public var liveModel: String
    /// For suggestions that come by themselves. The live model unless the user chose another.
    public var automaticModel: String
    public var summaryModel: String
    /// 0 means only when the user asks.
    public var suggestionInterval: TimeInterval
    public var translatesUnfinished: Bool
    public var summarizesAutomatically: Bool
    /// In US dollars. 0 means no limit.
    public var monthlyLimit: Double
    /// Nil means live translation is off.
    public var translationLanguage: String?

    public init(defaults: UserDefaults = .standard) {
        func text(_ key: String) -> String {
            (defaults.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let fullName = NSFullUserName()
        userName = [text(SettingsKey.userName), fullName, "User"].first { !$0.isEmpty } ?? "User"
        profile = UserProfile(
            role: text(SettingsKey.profileRole), organization: text(SettingsKey.profileOrganization),
            work: text(SettingsKey.profileWork), focus: text(SettingsKey.profileFocus), other: text(SettingsKey.profileOther)
        )
        transcription = STTProviderType(rawValue: text(SettingsKey.transcription)) ?? .appleSpeech
        let spoken = text(SettingsKey.spokenLanguage)
        spokenLanguage = spoken.isEmpty ? nil : spoken

        let provider = LLMProviderType(rawValue: text(SettingsKey.assistantProvider)) ?? .openrouter
        assistantProvider = provider
        customEndpoint = text(SettingsKey.customEndpoint)
        let live = text(SettingsKey.liveModel(provider))
        liveModel = live.isEmpty ? ModelCatalog.defaultModel(for: provider) : live
        let automatic = text(SettingsKey.automaticModel(provider))
        automaticModel = automatic.isEmpty ? liveModel : automatic
        let summary = text(SettingsKey.summaryModel(provider))
        summaryModel = summary.isEmpty ? liveModel : summary

        // A missing value reads as 0, which would silently turn the suggestions off.
        let interval = (defaults.object(forKey: SettingsKey.suggestionInterval) as? NSNumber)?.doubleValue ?? 10
        suggestionInterval = interval == 0 || interval >= 5 ? interval : 10
        translatesUnfinished = defaults.object(forKey: SettingsKey.translatesUnfinished) as? Bool ?? true
        summarizesAutomatically = defaults.object(forKey: SettingsKey.summarizesAutomatically) as? Bool ?? true
        monthlyLimit = max(0, defaults.double(forKey: SettingsKey.monthlyLimit))
        let language = text(SettingsKey.translationLanguage)
        translationLanguage = defaults.bool(forKey: SettingsKey.isTranslating) ? (language.isEmpty ? "en" : language) : nil
    }

    /// Where the optional Sidebrief server runs. Nothing is synced or checked until one is set.
    public static func backendURL(defaults: UserDefaults = .standard) -> URL? {
        guard AppDataLocation.isLive else { return nil }
        let address = [
            defaults.string(forKey: SettingsKey.backendAddress),
            ProcessInfo.processInfo.environment["SIDEBRIEF_API_URL"]
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard let address, let url = URL(string: address), url.isSafeServiceAddress else { return nil }
        return url
    }
}
