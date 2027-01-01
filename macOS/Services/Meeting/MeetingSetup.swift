import Foundation

/// What a meeting is made of. Tests replace the parts that need devices or the network.
@MainActor
public struct MeetingSetup {
    public var space: ContextSpace
    public var title: String
    public var agenda: String
    public var settings: AppSettings
    public var assistant: MeetingAssistant
    public var transcriber: any TranscriptionServiceProtocol
    /// Why the chosen transcription service can't be used, when Apple's is standing in for it or nothing is.
    public var transcriptionProblem: String?
    public var vocabulary: [CustomVocabularyItem]
    public var speakerProfiles: [SpeakerProfile]
    /// Names the person who sounds like the speaker of some lines, or nil. Nil itself when no voice may be recognized.
    public var matchVoice: (@Sendable ([TranscriptSegment]) async -> String?)?
    /// Whether there is anything to find for this space.
    public var hasMemory = true
    /// What this month had cost before the meeting.
    public var spentThisMonth: Double
    public var findMemory: @Sendable (String) async -> [MemoryPassage]

    public init(
        space: ContextSpace,
        title: String = "",
        agenda: String = "",
        settings: AppSettings,
        assistant: MeetingAssistant,
        transcriber: any TranscriptionServiceProtocol,
        transcriptionProblem: String? = nil,
        vocabulary: [CustomVocabularyItem] = [],
        speakerProfiles: [SpeakerProfile] = [],
        spentThisMonth: Double = 0,
        findMemory: @escaping @Sendable (String) async -> [MemoryPassage] = { _ in [] }
    ) {
        self.space = space
        self.title = title
        self.agenda = agenda
        self.settings = settings
        self.assistant = assistant
        self.transcriber = transcriber
        self.transcriptionProblem = transcriptionProblem
        self.vocabulary = vocabulary
        self.speakerProfiles = speakerProfiles
        self.spentThisMonth = spentThisMonth
        self.findMemory = findMemory
    }

    /// Builds a meeting from the user's settings, keys and saved notes.
    public static func current(
        space: ContextSpace,
        title: String = "",
        agenda: String = "",
        settings: AppSettings = AppSettings(),
        credentials: CredentialStore = .shared,
        store: LocalDatabaseStore = .shared,
        memory: MemorySettings = .shared,
        voices: VoiceLibrary? = nil
    ) -> MeetingSetup {
        let vocabulary = store.getVocabulary(spaceId: space.id)
        let profiles = store.getSpeakerProfiles(spaceId: space.id)
        let (transcriber, problem) = transcriber(
            settings: settings, space: space, credentials: credentials,
            vocabulary: vocabulary.map(\.phrase), names: profiles.map(\.name)
        )
        let facts = store.getMemoryFacts(for: space.id)
        var setup = MeetingSetup(
            space: space,
            title: title,
            agenda: agenda,
            settings: settings,
            assistant: assistant(settings: settings, space: space, credentials: credentials),
            transcriber: transcriber,
            transcriptionProblem: problem,
            vocabulary: vocabulary,
            speakerProfiles: profiles,
            spentThisMonth: store.spending(),
            findMemory: memory.finder(for: space.id, facts: facts) {
                PastMeetings.passages(in: store, spaceId: space.id)
            }
        )
        setup.hasMemory = !facts.isEmpty || memory.connections.contains { $0.spaceIds.contains(space.id) }
            || !store.getMeetings(spaceId: space.id).isEmpty
        setup.matchVoice = voices?.matcher(for: profiles)
        return setup
    }

    public static func assistant(
        settings: AppSettings,
        space: ContextSpace,
        credentials: CredentialStore = .shared
    ) -> MeetingAssistant {
        let provider = settings.assistantProvider
        let key = switch provider {
        case .openrouter: credentials.value(for: .openRouter)
        case .anthropic: credentials.value(for: .anthropic)
        case .openai: credentials.value(for: .openAI)
        case .custom: credentials.value(for: .customLLM)
        }
        let isAllowed = provider == .custom || space.allowedProviders.contains(provider.rawValue)
        return MeetingAssistant(
            provider: provider,
            apiKey: key,
            customEndpoint: settings.customEndpoint,
            liveModel: settings.liveModel,
            summaryModel: settings.summaryModel,
            automaticModel: settings.automaticModel,
            blockedBySpace: isAllowed ? nil : space.name
        )
    }

    /// Falls back to Apple's on-device speech recognition, and always says so.
    private static func transcriber(
        settings: AppSettings,
        space: ContextSpace,
        credentials: CredentialStore,
        vocabulary: [String],
        names: [String]
    ) -> (any TranscriptionServiceProtocol, String?) {
        func apple(because problem: String? = nil) -> (any TranscriptionServiceProtocol, String?) {
            let locale = settings.spokenLanguage.map(Locale.init(identifier:)) ?? .current
            let adapter = AppleSpeechTranscriptionAdapter(locale: locale)
            adapter.setCustomVocabulary(vocabulary + names)
            return (adapter, problem.map { "\($0) Apple's speech recognition is used instead." })
        }

        func whisper(_ key: String) -> WhisperTranscriptionAdapter {
            WhisperTranscriptionAdapter(apiKey: key, language: settings.spokenLanguage, vocabulary: vocabulary + names)
        }

        switch settings.transcription {
        case .appleSpeech:
            return apple()
        case .elevenlabs:
            let key = credentials.value(for: .elevenLabs)
            guard space.allowedProviders.contains("elevenlabs") else {
                return apple(because: "\(space.name) doesn't allow ElevenLabs.")
            }
            guard !key.isEmpty else { return apple(because: "Add your ElevenLabs API key in Settings.") }
            return (
                ElevenLabsStreamingSTTAdapter(
                    apiKey: key, languageCode: settings.spokenLanguage, vocabulary: vocabulary
                ),
                nil
            )
        case .whisper:
            let key = credentials.value(for: .openAI)
            guard space.allowedProviders.contains("openai") else {
                return apple(because: "\(space.name) doesn't allow OpenAI.")
            }
            guard !key.isEmpty else { return apple(because: "Add your OpenAI API key in Settings.") }
            // The audio must go where the settings say it goes.
            guard !key.hasPrefix("gsk_") else {
                return apple(because: "The OpenAI key is a Groq key. Choose Groq Whisper in Settings, Transcription.")
            }
            return (whisper(key), nil)
        case .groq:
            let key = credentials.value(for: .groq)
            guard space.allowedProviders.contains("groq") else {
                return apple(because: "\(space.name) doesn't allow Groq. You can change that in Settings, Spaces.")
            }
            guard key.hasPrefix("gsk_") else { return apple(because: "Add your Groq API key in Settings.") }
            return (whisper(key), nil)
        }
    }
}
