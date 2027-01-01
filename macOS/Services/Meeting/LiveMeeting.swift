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
    /// The microphone also hears the loudspeakers.
    case echo
    /// The month's spending limit is close or reached.
    case spending
    /// Something to know although everything works.
    case notice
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
    @Published public private(set) var suggestionsArePaused = false
    /// The month's spending limit is reached. What the user asks for still works.
    public private(set) var isOverLimit = false

    @Published public private(set) var chat: [ChatMessage] = []
    @Published public private(set) var isAnswering = false
    @Published public private(set) var chatError: String?
    /// The answer that is being written, or nil.
    @Published public private(set) var partialAnswer: String?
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
    /// What is wrong with each side of the call, so that one side can't hide the problem of the other.
    private var trackProblems: [AudioSourceType: String] = [:]
    private var sources: [String: AudioSourceType] = [:]
    private var echoes = 0
    private var chatWork: Task<Void, Never>?
    /// Who a speaker sounds like, by the speaker's label, until the user agrees or not.
    @Published public private(set) var voiceSuggestions: [String: String] = [:]
    /// How much speech of each speaker was already compared, in milliseconds.
    private var comparedSpeech: [String: Int64] = [:]
    private var voiceWork: Task<Void, Never>?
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
        showTranscriptionProblems()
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
            sources = Dictionary(tracks.map { ($0.id, $0.sourceType) }) { $1 }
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
        store.addSpending(usage.estimatedCostUSD)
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
        suggestionsArePaused = false
        isOverLimit = false
        chatWork?.cancel()
        chat = []
        partialAnswer = nil
        trackProblems = [:]
        sources = [:]
        echoes = 0
        isAnswering = false
        voiceSuggestions = [:]
        comparedSpeech = [:]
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
        assistance.profile = setup.settings.profile
        assistance.agenda = setup.agenda
        assistance.hasMemory = setup.hasMemory
        assistance.evaluationCadenceSeconds = setup.settings.suggestionInterval
        assistance.delegate = self
        self.assistance = assistance
        makeTranslator(setup.assistant)
        // The new translator starts without a language, also when the last meeting used the same one.
        translationLanguage = nil
        setTranslation(setup.settings.translationLanguage)
        checkLimit()
    }

    private func makeTranslator(_ assistant: MeetingAssistant) {
        let previews = setup?.settings.translatesUnfinished != false
        let preview: @Sendable ([TranscriptSegment], String) async throws -> Billed<[String: String]> = {
            try await assistant.translate($0, into: $1, quickly: true)
        }
        let translator = LiveTranslator(
            preview: previews ? preview : nil,
            translate: { try await assistant.translate($0, into: $1) }
        )
        translator.onPreview = { [weak self] id, text in
            guard let self, self.transcript.setPreview(text, for: id) else { return }
            self.segments = self.transcript.segments
        }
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
        voiceWork?.cancel()
        voiceWork = nil
        // The assistant stays for questions about the finished meeting, but its problems are over.
        problems[.echo] = nil
        problems[.microphone] = nil
        problems[.systemAudio] = nil
        problems[.notice] = nil
    }

    // MARK: - While it runs

    /// Uses changed settings straight away, except for the transcription service, which can't be swapped mid-meeting.
    public func apply(settings: AppSettings, assistant: MeetingAssistant) {
        guard setup != nil else { return }
        setup?.settings = settings
        setup?.assistant = assistant
        assistance?.assistant = assistant
        assistance?.userName = settings.userName
        assistance?.profile = settings.profile
        assistance?.evaluationCadenceSeconds = settings.suggestionInterval
        problems[.suggestions] = nil
        if translator != nil {
            translator?.setLanguage(nil, backlog: [])
            makeTranslator(assistant)
            translationLanguage = nil
            setTranslation(settings.translationLanguage)
        }
        checkLimit()
    }

    /// Stops the suggestions that come by themselves, while the recording and the transcript go on.
    public func pauseSuggestions(_ isPaused: Bool) {
        suggestionsArePaused = isPaused
        assistance?.isPaused = isPaused
    }

    /// Recording and transcription always go on. A meeting that isn't written down can't be repeated.
    private func checkLimit() {
        guard let setup else { return }
        let limit = setup.settings.monthlyLimit
        let spent = setup.spentThisMonth + usage.estimatedCostUSD
        let isOver = limit > 0 && spent >= limit
        let text: String? = if isOver {
            "This month's limit of \(MeetingFormat.cost(limit)) is reached. Automatic suggestions and translation have stopped. "
                + "Recording, transcription and what you ask for go on."
        } else if limit > 0, spent >= limit * 0.8 {
            "This month has cost \(MeetingFormat.cost(spent)) of your \(MeetingFormat.cost(limit)) limit."
        } else {
            nil
        }
        if problems[.spending] != text { problems[.spending] = text }
        guard isOver != isOverLimit else { return }
        isOverLimit = isOver
        assistance?.isOverLimit = isOver
        translate(into: translationLanguage)
    }

    private func translate(into language: String?) {
        translator?.setLanguage(
            isOverLimit ? nil : language, backlog: transcript.segments.filter { !$0.isProvisional && $0.translation == nil }
        )
    }

    public func setTranslation(_ language: String?) {
        guard language != translationLanguage || translator == nil else { return }
        translationLanguage = language
        assistance?.language = language.map { LanguageChoice.name(for: $0) }
        problems[.translation] = nil
        translate(into: language)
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
        voiceSuggestions[label] = nil
        assistance?.renameSpeaker(label, to: name)
        store.renameSpeakerInTranscript(meetingId: meeting.id, oldLabel: label, newLabel: name)
    }

    /// Compares speakers without a name with the voices the user allowed, first after a few seconds of speech and once more
    /// after a lot of it. The answer is only a suggestion.
    private func checkVoices() {
        guard let match = setup?.matchVoice, voiceWork == nil, let meetingId = meeting?.id else { return }
        let speech = Dictionary(grouping: segments.filter { !$0.isProvisional && $0.speakerLabel.hasPrefix("Speaker ") }, by: \.speakerLabel)
        let ready = speech.sorted { $0.key < $1.key }.first { label, lines in
            guard voiceSuggestions[label] == nil else { return false }
            let length = lines.reduce(0) { $0 + $1.endOffsetMs - $1.startOffsetMs }
            let compared = comparedSpeech[label] ?? 0
            return compared == 0 ? length >= 6_000 : compared < 25_000 && length >= 25_000
        }
        guard let (label, lines) = ready else { return }
        comparedSpeech[label] = lines.reduce(0) { $0 + $1.endOffsetMs - $1.startOffsetMs }
        voiceWork = Task { [weak self] in
            let name = await match(lines)
            guard let self, !Task.isCancelled, self.meeting?.id == meetingId else { return }
            self.voiceWork = nil
            // The user can have named the speaker in the meantime.
            if let name, self.segments.contains(where: { $0.speakerLabel == label }) { self.voiceSuggestions[label] = name }
        }
    }

    public func dismissVoiceSuggestion(for label: String) { voiceSuggestions[label] = nil }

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
        let asked = ChatMessage(meetingId: meeting.id, sender: .user, text: question)
        chat.append(asked)
        store.saveChatMessage(asked)
        chatError = nil
        partialAnswer = nil
        isAnswering = true
        let history = chat
        let spoken = transcript.segments
        let guidance = assistance?.guidance ?? setup.space.customPrompt

        chatWork = Task { [weak self] in
            do {
                let memory = await setup.findMemory(question)
                let answer = try await setup.assistant.answer(
                    history: history, transcript: spoken, memory: memory, agenda: setup.agenda, guidance: guidance
                ) { [weak self] text in
                    await self?.showAnswer(text)
                }
                guard !Task.isCancelled, let self else { return }
                self.add(answer.usage)
                let message = ChatMessage(meetingId: meeting.id, sender: .assistant, text: answer.value)
                self.chat.append(message)
                self.store.saveChatMessage(message)
                self.partialAnswer = nil
                self.isAnswering = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.partialAnswer = nil
                self.chatError = error.localizedDescription
                self.isAnswering = false
            }
        }
    }

    private func showAnswer(_ text: String) {
        if isAnswering { partialAnswer = text }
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
        case .notice(let message):
            problems[.notice] = message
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
        setProblem(message, on: track)
        openTracks.remove(track)
    }

    private func setProblem(_ message: String?, on track: String) {
        guard let source = sources[track], trackProblems[source] != message else { return }
        trackProblems[source] = message
        showTranscriptionProblems()
    }

    private func showTranscriptionProblems() {
        let you = trackProblems[.microphone], others = trackProblems[.systemAudio]
        let current: [String?] = if you == others {
            [you]
        } else {
            [you.map { "Your words: \($0)" }, others.map { "The other people's words: \($0)" }]
        }
        let text = ([setup?.transcriptionProblem] + current).compactMap { $0 }.joined(separator: " ")
        problems[.transcription] = text.isEmpty ? nil : text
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
        case .started(let trackId):
            setProblem(nil, on: trackId)
        case .provisional(let segment):
            let shown = transcript.apply(segment)
            segments = transcript.segments
            assistance?.handleProvisionalSegment(shown)
            if !shown.isFromUser { translator?.addUnfinished(shown) }
        case .committed(let segment):
            let finished = transcript.apply(segment)
            if finished.isFromUser, EchoFilter.isEcho(finished, of: transcript.segments) {
                removeEchoes([finished.id])
                return
            }
            segments = transcript.segments
            store.saveWhileRunning([finished])
            assistance?.handleCommittedSegment(finished)
            translator?.add(finished)
            // The two sides finish at different times, so the echo can be there first.
            if !finished.isFromUser { findEarlierEchoes() }
        case .relabeled(let id, let lines):
            relabel(id, as: lines)
        case .speakersMerged(let from, let into):
            let change = transcript.merge(from, into: into)
            guard change.from != change.into, let meeting else { return }
            segments = transcript.segments
            assistance?.renameSpeaker(change.from, to: change.into)
            store.renameSpeakerInTranscript(meetingId: meeting.id, oldLabel: change.from, newLabel: change.into)
        case .error(let trackId, let message):
            setProblem(message, on: trackId)
        case .closed(let trackId):
            openTracks.remove(trackId)
        }
    }

    private func relabel(_ id: String, as lines: [TranscriptSegment]) {
        let named = transcript.replace(id, with: lines)
        guard !named.isEmpty else { return }
        segments = transcript.segments
        store.saveWhileRunning(named)
        assistance?.replace(id, with: named)
        checkVoices()
        // The first part keeps the ID of the whole line, so a translation of the whole would now be wrong for it.
        if named.count > 1 { translator?.replace(id, with: named) }
    }

    private func findEarlierEchoes() {
        let recent = transcript.segments.suffix(12).filter { $0.isFromUser && !$0.isProvisional }
        removeEchoes(recent.filter { EchoFilter.isEcho($0, of: transcript.segments) }.map(\.id))
    }

    /// Leaves the lines out of the transcript and of what the assistant reads. The recording still has them.
    private func removeEchoes(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        transcript.remove(ids)
        segments = transcript.segments
        assistance?.remove(ids)
        translator?.remove(ids)
        store.deleteTranscriptSegments(ids: ids)
        echoes += ids.count
        if echoes >= 2 {
            problems[.echo] = "Your microphone also hears the other people from the loudspeakers, so their words are left out "
                + "of yours. Headphones give a cleaner transcript."
        }
    }

    private func applyTranslations(_ translations: [String: String]) {
        let changed = translations.compactMap { transcript.setTranslation($0.value, for: $0.key) }
        segments = transcript.segments
        store.saveWhileRunning(changed)
        assistance?.update(changed)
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
        checkLimit()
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
        // The meeting is already saved, so a later question is added to it.
        if phase == .idle, let meeting { store.addCost(used, toMeeting: meeting.id) }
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
        // The card can be pinned before all of it is there.
        if pinnedSuggestion?.id == card.id { pinnedSuggestion = card }
        store.saveSuggestion(card)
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
        // The services bill the two tracks separately.
        switch provider {
        case .elevenlabs: seconds / 3_600 * 0.22 * 2
        case .whisper: seconds / 60 * 0.006 * 2
        case .groq: seconds / 3_600 * 0.04 * 2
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
