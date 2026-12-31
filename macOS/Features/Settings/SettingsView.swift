import SwiftUI

enum SettingsTab: String {
    case general, profile, transcription, assistant, audio, spaces, server
}

public struct SettingsView: View {
    @AppStorage(SettingsKey.settingsTab) private var tab = SettingsTab.general

    public init() {}

    public var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            ProfileSettings().tabItem { Label("About you", systemImage: "person.crop.circle") }.tag(SettingsTab.profile)
            TranscriptionSettings().tabItem { Label("Transcription", systemImage: "waveform") }.tag(SettingsTab.transcription)
            AssistantSettings().tabItem { Label("Assistant", systemImage: "sparkles") }.tag(SettingsTab.assistant)
            AudioSettings().tabItem { Label("Audio", systemImage: "mic") }.tag(SettingsTab.audio)
            SpaceSettings().tabItem { Label("Spaces", systemImage: "square.stack") }.tag(SettingsTab.spaces)
            ServerSettings().tabItem { Label("Server", systemImage: "server.rack") }.tag(SettingsTab.server)
        }
        .frame(width: 620, height: 520)
    }
}

struct GeneralSettings: View {
    @AppStorage(SettingsKey.opensPanel) private var opensPanel = true
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @ObservedObject private var launch = LaunchAtLoginManager.shared
    @ObservedObject private var credentials = CredentialStore.shared
    @ObservedObject private var updates = UpdateCheckerService.shared
    @AppStorage(SettingsKey.checksForUpdates) private var checksForUpdates = true
    @State private var importResult: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open the floating panel when a recording starts", isOn: $opensPanel)
            } footer: {
                Text("The panel shows suggestions above your call. People can see it when you share your whole screen.").footnote()
            }
            Picker("Text size in meetings", selection: $scale) {
                Text("Small").tag(TextScalePreference.compact)
                Text("Medium").tag(TextScalePreference.regular)
                Text("Large").tag(TextScalePreference.spacious)
            }
            ShortcutPicker()
            Toggle(isOn: Binding(get: { launch.isEnabled }, set: { launch.setEnabled($0) })) {
                Text("Open Sidebrief when you log in")
                if let problem = launch.problem { Text(problem).foregroundStyle(.caution) }
            }
            if launch.needsApproval { Button("Open Login Items") { launch.openSystemSettings() } }
            Section {
                Toggle("Look for a new version every day", isOn: $checksForUpdates)
                LabeledContent {
                    Button("Check now") { Task { await updates.checkForUpdates(userInitiated: true) } }.disabled(updates.isChecking)
                } label: {
                    Text("Version \(updates.currentVersion)")
                    if let message = updates.statusMessage { Text(message) }
                }
                if updates.newRelease != nil { Button("See what's new") { updates.isPresentingUpdateSheet = true } }
            } header: {
                Text("Updates")
            } footer: {
                Text("Sidebrief asks GitHub for the number of the newest version. Nothing about you or your meetings is sent.").footnote()
            }
            Section {
                LabeledContent("API keys from a .env file") { Button("Import", action: importKeys) }
                if let importResult { Text(importResult).foregroundStyle(.quiet) }
                if let problem = credentials.errorMessage { Text(problem).foregroundStyle(.caution) }
            } footer: {
                Text("Keys are kept in the Keychain. Importing never replaces a key you already have.").footnote()
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            Text("Voice model: [WeSpeaker](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM) by the WeSpeaker team and pyannote, converted to Core ML by [Fluid Inference](https://huggingface.co/FluidInference/speaker-diarization-coreml), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).")
                .font(.caption).foregroundStyle(.quiet).padding(8)
        }
        .onAppear { launch.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in launch.refresh() }
        .sheet(isPresented: $updates.isPresentingUpdateSheet) { SoftwareUpdateSheet() }
    }

    private func importKeys() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = credentials.importMissing(fromEnvironmentFile: try String(contentsOf: url, encoding: .utf8))
            importResult = imported.isEmpty ? "No new keys were found in that file." : "Imported \(imported.count) keys."
        } catch {
            importResult = error.localizedDescription
        }
    }
}

/// Who the user is, so that suggestions fit them. All of it is optional.
struct ProfileSettings: View {
    @AppStorage(SettingsKey.userName) private var name = ""
    @AppStorage(SettingsKey.profileRole) private var role = ""
    @AppStorage(SettingsKey.profileOrganization) private var organization = ""
    @AppStorage(SettingsKey.profileWork) private var work = ""
    @AppStorage(SettingsKey.profileFocus) private var focus = ""
    @AppStorage(SettingsKey.profileOther) private var other = ""

    var body: some View {
        Form {
            Section {
                TextField("Your name", text: $name, prompt: Text(NSFullUserName()))
                TextField("Role", text: $role, prompt: Text("For example, head of security"))
                TextField("Company or organization", text: $organization, prompt: Text("Where you work"))
            }
            Section {
                long("What you do", $work, "What you are responsible for, and for whom")
                long("Focus right now", $focus, "The project, goal or problem that matters most at the moment")
                long("Anything else", $other, "Your background, age, pronouns, or how you like to come across")
            } footer: {
                Text("Everything here is optional and saved on this Mac. It is sent to your AI service with suggestions, questions and summaries, so leave out what it shouldn't know. Changes apply at once, also during a meeting. Instructions for one kind of meeting belong in Spaces.").footnote()
            }
        }
        .formStyle(.grouped)
    }

    private func long(_ title: String, _ text: Binding<String>, _ example: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            TextField(title, text: text, prompt: .hint(example), axis: .vertical)
                .lineLimit(2...5)
                .labelsHidden()
                .multilineTextAlignment(.leading)
        }
    }
}

struct TranscriptionSettings: View {
    @AppStorage(SettingsKey.transcription) private var provider = STTProviderType.appleSpeech
    @AppStorage(SettingsKey.spokenLanguage) private var language = ""
    @Credential(.elevenLabs) private var elevenLabsKey
    @Credential(.openAI) private var openAIKey
    @Credential(.groq) private var groqKey

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: $provider) {
                    ForEach(STTProviderType.allCases) { Text($0.displayName).tag($0) }
                }
                switch provider {
                case .appleSpeech: EmptyView()
                case .elevenlabs:
                    SecureField("ElevenLabs API key", text: $elevenLabsKey, prompt: Text("Paste your key"))
                    ConnectionCheck { try await ElevenLabsStreamingSTTAdapter(apiKey: elevenLabsKey).check() }
                        .disabled(elevenLabsKey.isEmpty)
                case .whisper:
                    SecureField("OpenAI API key", text: $openAIKey, prompt: Text("Paste your key"))
                    if openAIKey.hasPrefix("gsk_") {
                        Text("This is a Groq key. Choose Groq Whisper above and paste it there.").foregroundStyle(.caution)
                    }
                case .groq: SecureField("Groq API key", text: $groqKey, prompt: Text("Paste your key"))
                }
            } footer: {
                Text(about).footnote()
            }
            Section {
                Picker("Spoken language", selection: $language) {
                    Text(provider == .appleSpeech ? "This Mac's language" : "Detect it").tag("")
                    Divider()
                    ForEach(LanguageChoice.all) { Text($0.name).tag($0.id) }
                }
            } footer: {
                Text("Changes apply to the next meeting.").footnote()
            }
        }
        .formStyle(.grouped)
    }

    private var about: String {
        switch provider {
        case .appleSpeech: "Free, and works on this Mac when the language supports it. It listens for one language at a time and can't tell the other people apart."
        case .elevenlabs: "Tells the other people apart, and works in meetings with more than one language. Audio is sent to ElevenLabs, at about $0.44 for each hour of meeting. Words in a space's vocabulary add about 20%."
        case .whisper: "Audio is sent to OpenAI every few seconds, so text appears later than with the others. It can't tell the other people apart."
        case .groq: "Audio is sent to Groq every few seconds. It is the cheapest online service, at about $0.08 for each hour of meeting, and can't tell the other people apart. Each space has to allow Groq, in Spaces."
        }
    }
}

struct AssistantSettings: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(SettingsKey.assistantProvider) private var provider = LLMProviderType.openrouter
    @AppStorage(SettingsKey.customEndpoint) private var endpoint = ""
    @AppStorage(SettingsKey.suggestionInterval) private var interval = 10.0
    @AppStorage(SettingsKey.summarizesAutomatically) private var summarizes = true
    @AppStorage(SettingsKey.translatesUnfinished) private var translatesUnfinished = true
    @AppStorage(SettingsKey.monthlyLimit) private var limit = 0.0
    @State private var spent = 0.0

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: $provider) {
                    ForEach(LLMProviderType.allCases) { Text($0.displayName).tag($0) }
                }
                switch provider {
                case .openrouter: KeyField(title: "OpenRouter API key", account: .openRouter)
                case .anthropic: KeyField(title: "Anthropic API key", account: .anthropic)
                case .openai: KeyField(title: "OpenAI API key", account: .openAI)
                case .custom:
                    TextField("Address", text: $endpoint, prompt: Text(LLMClient.defaultCustomEndpoint))
                    KeyField(title: "Key, if it needs one", account: .customLLM)
                }
            } footer: {
                Text("The transcript and matching memory passages are sent to this service. OpenRouter gives you ChatGPT, Claude and Gemini with one key.").footnote()
            }
            Section {
                ModelPicker(title: "During meetings", key: SettingsKey.liveModel(provider), provider: provider)
                ModelPicker(
                    title: "Automatic suggestions", key: SettingsKey.automaticModel(provider), provider: provider,
                    unset: "Same as during meetings"
                )
                ModelPicker(title: "For summaries", key: SettingsKey.summaryModel(provider), provider: provider)
            } header: {
                Text("Models")
            } footer: {
                Text("Automatic suggestions come while people talk and make up most of the cost. Questions, decisions and your own requests use the model for meetings.").footnote()
            }
            .id(provider)
            Section {
                Picker("Suggest while people talk", selection: $interval) {
                    Text("Only when I ask").tag(0.0)
                    Text("Every 8 seconds").tag(8.0)
                    Text("Every 10 seconds").tag(10.0)
                    Text("Every 20 seconds").tag(20.0)
                    Text("Every minute").tag(60.0)
                }
                Toggle("Translate sentences while they are being said", isOn: $translatesUnfinished)
                Toggle("Write a summary when a meeting ends", isOn: $summarizes)
            } footer: {
                Text("With \u{201C}Only when I ask\u{201D}, questions don't start a suggestion either. Press Help me answer or the shortcut. Translating unfinished sentences shows their meaning sooner and asks the AI service more often. It applies only while you translate.").footnote()
            }
            Section {
                TextField("Monthly limit in dollars", value: $limit, format: .number.precision(.fractionLength(0...2)), prompt: Text("0 for no limit"))
                LabeledContent("Spent this month", value: "about \(MeetingFormat.cost(spent))")
            } footer: {
                Text("At the limit, automatic suggestions, translation and automatic summaries stop until next month. Recording, transcription and what you ask for go on, so a month can cost a little more. The amount is an estimate, counted from this version on, and leaves out models whose price Sidebrief doesn't know.").footnote()
            }
            .onAppear { spent = model.store.spending() }
            // One short question, which costs next to nothing.
            ConnectionCheck {
                let assistant = MeetingSetup.assistant(settings: AppSettings(), space: model.activeSpace)
                let question = ChatMessage(meetingId: "", sender: .user, text: "Reply with the word ready.")
                _ = try await assistant.answer(history: [question], transcript: [], memory: [], guidance: "")
            }
        }
        .formStyle(.grouped)
    }
}

private struct KeyField: View {
    let title: String
    @Credential private var key: String

    init(title: String, account: CredentialAccount) {
        self.title = title
        _key = Credential(account)
    }

    var body: some View { SecureField(title, text: $key, prompt: Text("Paste it here")) }
}

private struct ModelPicker: View {
    let title: String
    let provider: LLMProviderType
    let unset: String
    @AppStorage private var model: String
    @State private var isTyping = false

    init(title: String, key: String, provider: LLMProviderType, unset: String = "Recommended") {
        self.title = title
        self.unset = unset
        self.provider = provider
        _model = AppStorage(wrappedValue: "", key)
    }

    private var choices: [ModelChoice] { ModelCatalog.choices(for: provider) }

    var body: some View {
        if choices.isEmpty || isTyping || (!model.isEmpty && !choices.contains { $0.id == model }) {
            HStack {
                TextField(title, text: $model, prompt: Text("Model ID"))
                if !choices.isEmpty {
                    Button("Choose from list") {
                        model = ""
                        isTyping = false
                    }
                }
            }
        } else {
            Picker(title, selection: Binding(
                get: { model },
                set: { choice in if choice == "other" { isTyping = true } else { model = choice } }
            )) {
                Text(unset).tag("")
                ForEach(choices) { choice in
                    Text("\(choice.name), \(price(choice.inputPrice)) in and \(price(choice.outputPrice)) out").tag(choice.id)
                }
                Divider()
                Text("Another model").tag("other")
            }
            .help("Prices are for a million tokens")
        }
    }

    private func price(_ dollars: Double) -> String {
        dollars.formatted(.currency(code: "USD").precision(.fractionLength(0...2)))
    }
}

/// Tries a service, so a wrong key shows up here and not in a meeting.
struct ConnectionCheck: View {
    let test: @MainActor () async throws -> Void
    @State private var result: String?
    @State private var worked = false
    @State private var isChecking = false

    var body: some View {
        LabeledContent {
            HStack {
                if isChecking { ProgressView().controlSize(.small) }
                Button("Check", action: check).disabled(isChecking)
            }
        } label: {
            Text("Connection")
            if let result { Text(result).foregroundStyle(worked ? Color.good : Color.caution) }
        }
    }

    private func check() {
        isChecking = true
        result = nil
        Task {
            do {
                try await test()
                worked = true
                result = "It works."
            } catch {
                worked = false
                result = error.localizedDescription
            }
            isChecking = false
        }
    }
}

struct AudioSettings: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var checks = AudioChecks()
    @AppStorage(SettingsKey.microphone) private var microphone = ""
    @State private var microphones: [AudioInput] = []
    @State private var stored: Int64 = 0

    var body: some View {
        Form {
            Section("Permissions") { PermissionRows(checks: checks) }
            Section {
                Picker("Microphone to use", selection: $microphone) {
                    Text("The one in System Settings").tag("")
                    Divider()
                    ForEach(microphones) { Text($0.name).tag($0.id) }
                    if !microphone.isEmpty, !microphones.contains(where: { $0.id == microphone }) {
                        Text("Not connected now").tag(microphone)
                    }
                }
                .onChange(of: microphone) { checks.stop() }
            } footer: {
                Text("Choose the one your call app uses. A change applies to the next meeting.").footnote()
            }
            Section {
                test("Microphone", .microphone, checks.toggleMicrophoneTest)
                test("The Mac's sound", .systemAudio, checks.toggleSystemAudioTest)
            } header: {
                Text("Test")
            } footer: {
                Text("Speak, or play something, and the bar should move.").footnote()
            }
            Section {
                LabeledContent("Recordings on this Mac", value: stored.formatted(.byteCount(style: .file)))
            } footer: {
                Text("An hour takes about 700 MB. In Spaces you choose how long recordings are kept. You can also delete the recording of one meeting and keep its transcript.").footnote()
            }
        }
        .formStyle(.grouped)
        .onAppear {
            checks.refresh()
            microphones = AudioInput.all()
            stored = model.store.recordingSizes().values.reduce(0, +)
        }
        .onDisappear { checks.stop() }
    }

    private func test(_ title: String, _ source: AudioSourceType, _ toggle: @escaping () -> Void) -> some View {
        LabeledContent {
            HStack {
                if let level = checks.levels[source] { ProgressView(value: Double(level)).frame(width: 100) }
                Button(checks.levels[source] == nil ? "Test" : "Stop", action: toggle)
                    .accessibilityLabel(checks.levels[source] == nil ? "Test \(title)" : "Stop testing \(title)")
            }
        } label: {
            Text(title)
            if let problem = checks.problems[source] { Text(problem).foregroundStyle(.caution) }
        }
    }
}

struct PermissionRows: View {
    @ObservedObject var checks: AudioChecks

    var body: some View {
        row("Microphone", "Records you.", checks.isMicrophoneAllowed, .microphone, canAsk: checks.canAskForMicrophone) {
            checks.askForMicrophone()
        }
        row("The Mac's sound", "Records the other people in a call. macOS calls this screen recording. Reopen Sidebrief after you allow it.",
            checks.isSystemAudioAllowed, .systemAudio, canAsk: checks.canAskForSystemAudio) { checks.askForSystemAudio() }
        row("Speech recognition", "Only for Apple's transcription.", checks.isSpeechAllowed, .speech, canAsk: checks.canAskForSpeech) {
            checks.askForSpeech()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checks.refresh()
        }
    }

    private func row(
        _ title: String, _ reason: String, _ isAllowed: Bool, _ settings: PrivacySettings,
        canAsk: Bool, ask: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(reason).font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if isAllowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.good)
            } else if canAsk {
                Button("Allow", action: ask).accessibilityLabel("Allow \(title)")
            } else {
                // macOS asks only once. After that, only System Settings can change the answer.
                Button("Open System Settings") { settings.open() }
            }
        }
    }
}

struct ServerSettings: View {
    @AppStorage(SettingsKey.backendAddress) private var address = ""
    @ObservedObject private var license = LicenseManager.shared
    @ObservedObject private var sync = SyncEngine.shared
    @State private var key = ""

    private var isSyncing: Bool {
        if case .syncing = sync.status { return true }
        return false
    }

    private var syncText: String {
        switch sync.status {
        case .idle: return "Nothing copied since Sidebrief opened"
        case .syncing(let remaining): return "Copying, \(remaining) to go"
        case .synced(let date): return "Up to date at \(date.formatted(date: .omitted, time: .shortened))"
        case .waiting(let items, let reason): return "\(items) waiting. \(reason)"
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address, prompt: Text("https://"))
                if !address.isEmpty, AppSettings.backendURL() == nil {
                    Text("Use https, or http for a server on this Mac.").foregroundStyle(.caution)
                }
                KeyField(title: "Access token", account: .server)
            } footer: {
                Text("Optional. When you run your own Sidebrief server, transcripts, summaries and saved facts are copied to it, and that server can read them. Recordings always stay on this Mac. Without an address your meetings are sent only to the transcription, AI and memory services you choose.").footnote()
            }
            if AppSettings.backendURL() != nil {
                Section("Copy") {
                    LabeledContent("Status", value: syncText)
                    Button("Copy now") { sync.syncInBackground() }.disabled(isSyncing)
                }
                Section("License") {
                    if license.isLicensed {
                        LabeledContent("Key", value: license.maskedKey)
                        Button("Remove the license") { license.deactivate() }
                    } else {
                        TextField("Key", text: $key)
                        Button("Activate") { Task { _ = await license.activate(key: key) } }.disabled(key.isEmpty || license.isValidating)
                    }
                    if let message = license.statusMessage { Text(message).foregroundStyle(.quiet) }
                }
            }
        }
        .formStyle(.grouped)
    }
}
