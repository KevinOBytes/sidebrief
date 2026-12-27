import Foundation

/// The parts of audio capture that a meeting uses.
public protocol MeetingAudio: Sendable {
    var events: AsyncStream<CaptureEvent> { get }
    func start(meetingId: String, onAudio: @escaping @Sendable (CapturedAudio) -> Void) async throws -> [AudioTrack]
    func setPaused(_ isPaused: Bool)
    func stop() async
}

extension AudioCaptureService: MeetingAudio {}

/// Something that is wrong right now and what part of the meeting it affects.
public enum MeetingProblem: Hashable, Sendable {
    case microphone
    case systemAudio
    case transcription
    case suggestions
    case translation
    case memory
}

/// The numbers that change every moment. They are apart from `LiveMeeting` because every view that observes an object is
/// drawn again when any of its values changes, and the transcript shouldn't be drawn again for a sound level.
@MainActor
public final class LiveMeters: ObservableObject {
    @Published public fileprivate(set) var levels: [AudioSourceType: AudioLevelMeter] = [:]
    @Published public fileprivate(set) var elapsed: TimeInterval = 0
    @Published public fileprivate(set) var usage = TokenUsage()

    /// What an hour costs at the rate so far, or nil while it is too early to say.
    public var costPerHour: Double? {
        elapsed >= 60 ? usage.estimatedCostUSD / elapsed * 3_600 : nil
    }
}

/// Runs one meeting at a time: records it, transcribes it, and helps the user while it happens.
///
/// Recording comes first. Everything else can fail without stopping it, and each failure is shown in `problems`
/// until it is over.
@MainActor
public final class LiveMeeting: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case idle
        case starting
        case recording
        case paused
        case finishing
    }

    @Published public private(set) var phase = Phase.idle
    @Published public private(set) var meeting: Meeting?
    @Published public private(set) var segments: [TranscriptSegment] = []
    @Published public private(set) var problems: [MeetingProblem: String] = [:]
    /// Why the last start failed.
    @Published public private(set) var startError: String?
    public let meters = LiveMeters()
    public private(set) var elapsed: TimeInterval {
        get { meters.elapsed }
        set { meters.elapsed = newValue }
    }
    public private(set) var usage: TokenUsage {
        get { meters.usage }
        set { meters.usage = newValue }
    }

    @Published public private(set) var suggestion: SuggestionCard?
    /// Stays in place while new suggestions arrive.
    @Published public private(set) var pinnedSuggestion: SuggestionCard?
    @Published public private(set) var isSuggesting = false

    @Published public private(set) var chat: [ChatMessage] = []
    @Published public private(set) var isAnswering = false
    @Published public private(set) var chatError: String?
    @Published public private(set) var translationLanguage: String?

    /// Called with the saved meeting after it has stopped.
    public var onFinished: ((Meeting) -> Void)?

    private let audio: any MeetingAudio
    private let store: LocalDatabaseStore
    private var setup: MeetingSetup?
    private var transcript = TranscriptAssembler()
    private var assistance: AssistanceCoordinator?
    private var translator: LiveTranslator?

    private var captureEvents: Task<Void, Never>?
    private var transcriptEvents: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var feeds: [AudioSourceType: AsyncStream<CapturedAudio>.Continuation] = [:]
    private var feedWork: [Task<Void, Never>] = []
    private var openTracks: Set<String> = []
    private var chatWork: Task<Void, Never>?
    private var runningSince: ContinuousClock.Instant?
    private var elapsedBefore: TimeInterval = 0
    /// Longer than any transcription service waits for its own last words.
    private let finalWordsLimit: Duration

    public init(
        audio: any MeetingAudio = AudioCaptureService(),
        store: LocalDatabaseStore = .shared,
        finalWordsLimit: Duration = .seconds(8)
    ) {
        self.audio = audio
        self.store = store
        self.finalWordsLimit = finalWordsLimit
        captureEvents = Task { [weak self, events = audio.events] in
            for await event in events { self?.handle(event) }
        }
    }

    deinit {
        captureEvents?.cancel()
    }

    public var isActive: Bool { phase != .idle }

    // MARK: - Start and stop

    public func start(_ setup: MeetingSetup) async {
        guard phase == .idle else { return }
        reset()
        phase = .starting
        self.setup = setup

        let started = Date()
        let typedTitle = setup.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = typedTitle.isEmpty ? "Meeting, \(started.formatted(date: .abbreviated, time: .shortened))" : typedTitle
        let meeting = Meeting(
            spaceId: setup.space.id, title: title, actualStartTime: started, state: .recording, agenda: setup.agenda
        )
        self.meeting = meeting
        problems[.transcription] = setup.transcriptionProblem
        startHelpers(setup, meetingId: meeting.id)
        listen(to: setup.transcriber)

        // Audio waits in these until the transcription service is ready for it.
        var streams: [AudioSourceType: AsyncStream<CapturedAudio>] = [:]
        for source in [AudioSourceType.microphone, .systemAudio] {
            let (stream, feed) = AsyncStream.makeStream(of: CapturedAudio.self)
            streams[source] = stream
            feeds[source] = feed
        }

        do {
            let feeds = feeds
            let tracks = try await audio.start(meetingId: meeting.id) { audio in
                feeds[audio.track.sourceType]?.yield(audio)
            }
            // Saved at once, so that a crash can't lose the meeting.
            store.saveMeeting(meeting)
            openTracks = Set(tracks.map(\.id))
            feedWork = tracks.compactMap { track in
                streams[track.sourceType].map { transcribe($0, track: track, with: setup.transcriber) }
            }
            phase = .recording
            startClock()
        } catch {
            startError = error.localizedDescription
            endHelpers()
            self.meeting = nil
            phase = .idle
        }
    }

    public func pause() {
        guard phase == .recording else { return }
        audio.setPaused(true)
        elapsedBefore = currentElapsed
        runningSince = nil
        meters.levels = [:]
        phase = .paused
    }

    public func resume() {
        guard phase == .paused else { return }
        audio.setPaused(false)
        runningSince = .now
        phase = .recording
    }

    /// Stops in the order that loses nothing: capture first, then the last words, then the meeting itself.
    public func stop() async {
        guard phase == .recording || phase == .paused, var meeting else { return }
        elapsedBefore = currentElapsed
        runningSince = nil
        elapsed = elapsedBefore
        phase = .finishing
        clock?.cancel()
        assistance?.stop()

        await audio.stop()
        feeds.values.forEach { $0.finish() }
        await wait(within: finalWordsLimit) { self.openTracks.isEmpty }
        feedWork.forEach { $0.cancel() }
        await translator?.finish(within: .seconds(5))

        transcript.dropUnfinished()
        segments = transcript.segments
        endHelpers()

        meeting.title = self.meeting?.title ?? meeting.title
        meeting.actualEndTime = Date()
        meeting.updatedAt = Date()
        meeting.state = .completed
        meeting.totalPromptTokens = usage.promptTokens
        meeting.totalCompletionTokens = usage.completionTokens
        meeting.estimatedCostUSD = usage.estimatedCostUSD
        store.saveMeeting(meeting)
        self.meeting = meeting
        meters.levels = [:]
        phase = .idle
        onFinished?(meeting)
    }

    /// Clears the finished meeting from the live screen.
    public func clear() {
        guard phase == .idle else { return }
        reset()
    }

    private func reset() {
        transcript = TranscriptAssembler()
        segments = []
        meeting = nil
        problems = [:]
        startError = nil
        suggestion = nil
        pinnedSuggestion = nil
        isSuggesting = false
        chatWork?.cancel()
        chat = []
        isAnswering = false
        chatError = nil
        usage = TokenUsage()
        elapsed = 0
        elapsedBefore = 0
        meters.levels = [:]
    }

    private func startHelpers(_ setup: MeetingSetup, meetingId: String) {
        let assistance = AssistanceCoordinator(
            meetingId: meetingId,
            assistant: setup.assistant,
            instructions: setup.space.customPrompt,
            userName: setup.settings.userName,
            findMemory: setup.findMemory
        )
        assistance.vocabulary = setup.vocabulary
        assistance.speakerProfiles = setup.speakerProfiles
        assistance.evaluationCadenceSeconds = setup.settings.suggestionInterval
        assistance.delegate = self
        self.assistance = assistance
        makeTranslator(setup.assistant)
        setTranslation(setup.settings.translationLanguage)
    }

    private func makeTranslator(_ assistant: MeetingAssistant) {
        let translator = LiveTranslator { try await assistant.translate($0, into: $1) }
        translator.onUsage = { [weak self] in self?.add($0) }
        translator.onProblem = { [weak self] in self?.problems[.translation] = $0 }
        translator.onTranslated = { [weak self] in self?.applyTranslations($0) }
        self.translator = translator
    }

    private func endHelpers() {
        transcriptEvents?.cancel()
        clock?.cancel()
        assistance?.stop()
        feeds.values.forEach { $0.finish() }
        feeds = [:]
        feedWork = []
        openTracks = []
        translator = nil
        // The assistant stays for questions about the finished meeting, but its problems are over.
        problems[.microphone] = nil
        problems[.systemAudio] = nil
    }

    // MARK: - While it runs

    /// Uses changed settings straight away, except for the transcription service, which can't be swapped mid-meeting.
    public func apply(settings: AppSettings, assistant: MeetingAssistant) {
        guard setup != nil else { return }
        setup?.settings = settings
        setup?.assistant = assistant
        assistance?.assistant = assistant
        assistance?.userName = settings.userName
        assistance?.evaluationCadenceSeconds = settings.suggestionInterval
        problems[.suggestions] = nil
        if translator != nil {
            translator?.setLanguage(nil, backlog: [])
            makeTranslator(assistant)
            translationLanguage = nil
            setTranslation(settings.translationLanguage)
        }
    }

    public func setTranslation(_ language: String?) {
        guard language != translationLanguage || translator == nil else { return }
        translationLanguage = language
        problems[.translation] = nil
        translator?.setLanguage(language, backlog: transcript.segments.filter { !$0.isProvisional && $0.translation == nil })
    }

    public func rename(title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, meeting != nil else { return }
        meeting?.title = title
        if let meeting { store.saveMeeting(meeting) }
    }

    public func renameSpeaker(_ label: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != label, let meeting else { return }
        transcript.rename(label, to: name)
        segments = transcript.segments
        store.renameSpeakerInTranscript(meetingId: meeting.id, oldLabel: label, newLabel: name)
    }

    public func requestHelp() {
        guard phase == .recording || phase == .paused else { return }
        assistance?.requestImmediateHelp()
    }

    public func pin(_ card: SuggestionCard?) {
        pinnedSuggestion = card
    }

    /// Asks about this meeting, during it or after it.
    public func ask(_ question: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAnswering, let setup, let meeting else { return }
        chat.append(ChatMessage(meetingId: meeting.id, sender: .user, text: question))
        chatError = nil
        isAnswering = true
        let history = chat
        let spoken = transcript.segments
        let guidance = assistance?.guidance ?? setup.space.customPrompt

        chatWork = Task { [weak self] in
            do {
                let memory = await setup.findMemory(question)
                let answer = try await setup.assistant.answer(
                    history: history, transcript: spoken, memory: memory, guidance: guidance
                )
                guard !Task.isCancelled, let self else { return }
                self.add(answer.usage)
                self.chat.append(ChatMessage(meetingId: meeting.id, sender: .assistant, text: answer.value))
                self.isAnswering = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.chatError = error.localizedDescription
                self.isAnswering = false
            }
        }
    }

    public func setMemoryProblem(_ problem: String?) {
        if problems[.memory] != problem { problems[.memory] = problem }
    }

    // MARK: - Audio and transcript

    private func handle(_ event: CaptureEvent) {
        switch event {
        case .level(let source, let meter):
            if phase == .recording { meters.levels[source] = meter }
        case .savedChunk(let chunk):
            store.saveAudioChunk(chunk)
        case .problem(let source, let message):
            problems[source == .microphone ? .microphone : .systemAudio] = message
        }
    }

    private func transcribe(
        _ stream: AsyncStream<CapturedAudio>,
        track: AudioTrack,
        with transcriber: any TranscriptionServiceProtocol
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await transcriber.startSession(meetingId: track.meetingId, track: track)
                for await audio in stream {
                    try await transcriber.sendAudioChunk(
                        trackId: track.id, pcmData: audio.pcm, sampleCount: audio.sampleCount, offsetMs: audio.startMs
                    )
                }
                try await transcriber.endSession(trackId: track.id)
            } catch {
                await self?.transcriptionFailed(track: track.id, error.localizedDescription)
            }
        }
    }

    private func transcriptionFailed(track: String, _ message: String) {
        problems[.transcription] = message
        openTracks.remove(track)
    }

    private func listen(to transcriber: any TranscriptionServiceProtocol) {
        transcriptEvents = Task { [weak self, events = transcriber.eventStream] in
            for await event in events {
                guard !Task.isCancelled else { return }
                self?.handle(event)
            }
        }
    }

    private func handle(_ event: TranscriptionEvent) {
        switch event {
        case .started:
            problems[.transcription] = setup?.transcriptionProblem
        case .provisional(let segment):
            let shown = transcript.apply(segment)
            segments = transcript.segments
            assistance?.handleProvisionalSegment(shown)
        case .committed(let segment):
            let finished = transcript.apply(segment)
            segments = transcript.segments
            store.saveTranscriptSegments([finished])
            assistance?.handleCommittedSegment(finished)
            translator?.add(finished)
        case .error(_, let message):
            problems[.transcription] = message
        case .closed(let trackId):
            openTracks.remove(trackId)
        }
    }

    private func applyTranslations(_ translations: [String: String]) {
        let changed = translations.compactMap { transcript.setTranslation($0.value, for: $0.key) }
        segments = transcript.segments
        store.saveTranscriptSegments(changed)
    }

    // MARK: - Clock and cost

    private var currentElapsed: TimeInterval {
        guard let runningSince else { return elapsedBefore }
        return elapsedBefore + TimeInterval((ContinuousClock.now - runningSince).components.seconds)
    }

    private func startClock() {
        runningSince = .now
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard phase == .recording else { return }
        elapsed = currentElapsed
        var usage = usage
        let before = TranscriptionCost.dollars(usage.audioDurationSeconds, with: setup?.transcriberKind)
        usage.audioDurationSeconds = elapsed
        usage.estimatedCostUSD += TranscriptionCost.dollars(elapsed, with: setup?.transcriberKind) - before
        self.usage = usage
        assistance?.checkPeriodicCadence()
    }

    private func add(_ used: LLMUsage) {
        usage.promptTokens += used.promptTokens
        usage.completionTokens += used.completionTokens
        usage.totalTokens = usage.promptTokens + usage.completionTokens
        usage.queryCount += 1
        if let cost = used.costUSD {
            usage.estimatedCostUSD += cost
        } else {
            usage.isCostIncomplete = true
        }
    }

    private func wait(within limit: Duration, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

extension LiveMeeting: AssistanceCoordinatorDelegate {
    public func assistance(_ coordinator: AssistanceCoordinator, didSuggest card: SuggestionCard) {
        suggestion = card
        problems[.suggestions] = nil
    }

    public func assistance(_ coordinator: AssistanceCoordinator, didFail message: String) {
        problems[.suggestions] = message
    }

    public func assistance(_ coordinator: AssistanceCoordinator, isWorking: Bool) {
        isSuggesting = isWorking
    }

    public func assistance(_ coordinator: AssistanceCoordinator, didUse usage: LLMUsage) {
        add(usage)
    }
}

/// An estimate of what live transcription costs.
enum TranscriptionCost {
    static func dollars(_ seconds: TimeInterval, with provider: STTProviderType?) -> Double {
        // ElevenLabs and OpenAI bill the two tracks separately.
        switch provider {
        case .elevenlabs: seconds / 3_600 * 0.22 * 2
        case .whisper: seconds / 60 * 0.006 * 2
        default: 0
        }
    }
}

private extension MeetingSetup {
    /// The service that is really in use, which is Apple's when the chosen one can't be.
    var transcriberKind: STTProviderType {
        transcriptionProblem == nil ? settings.transcription : .appleSpeech
    }
}
