import Foundation
import NaturalLanguage

@MainActor
public protocol AssistanceCoordinatorDelegate: AnyObject {
    /// Called twice for one card: with its main response, and again when the rest of it is written.
    func assistance(_ coordinator: AssistanceCoordinator, didSuggest card: SuggestionCard)
    func assistance(_ coordinator: AssistanceCoordinator, didFail message: String)
    func assistance(_ coordinator: AssistanceCoordinator, isWorking: Bool)
    func assistance(_ coordinator: AssistanceCoordinator, didUse usage: LLMUsage)
}

/// Decides when to ask for a suggestion while people talk, and drops answers that come too late.
@MainActor
public final class AssistanceCoordinator {
    public weak var delegate: (any AssistanceCoordinatorDelegate)?

    public let meetingId: String
    public var userName: String
    /// The space's own instructions.
    public var instructions: String
    public var vocabulary: [CustomVocabularyItem] = []
    public var speakerProfiles: [SpeakerProfile] = []
    public var profile = UserProfile()
    public var agenda = ""
    /// The user's own language while translation is on, by its name.
    public var language: String?
    /// 0 means only when the user asks.
    public var evaluationCadenceSeconds: TimeInterval = 10
    /// The user wants no suggestions for now. Asking for help still works.
    public var isPaused = false
    /// The month's spending limit is reached, so nothing is sent that the user didn't ask for.
    public var isOverLimit = false
    private var suggestsByItself: Bool { !isPaused && !isOverLimit && evaluationCadenceSeconds > 0 }
    public var assistant: MeetingAssistant {
        // New settings can fix whatever stopped the automatic suggestions.
        didSet { quietUntil = .distantPast }
    }

    /// False when there is nothing to search, so that no time is spent on searching it well.
    public var hasMemory = true
    /// The language of the user's notes, as far as the Mac can tell.
    var ownLanguage = Locale.current.language.languageCode?.identifier ?? "en"
    private let findMemory: @Sendable (String) async -> [MemoryPassage]
    private let now: () -> Date
    public private(set) var transcript: [TranscriptSegment] = []
    private var provisional: [String: TranscriptSegment] = [:]
    private var revision = 0

    /// Notes on the lines that are no longer in `transcript`, and the lines that still have to be added to them.
    private(set) var notes = ""
    private var unnoted: [TranscriptSegment] = []
    private var notesTask: Task<Void, Never>?

    /// Waits for a pause in an unfinished question, so that the answer can start before the line is finished.
    private var pauseTask: Task<Void, Never>?
    private let questionPause: Duration
    /// The unfinished question that was already sent.
    private var early: (id: String, words: [Substring])?

    private var task: Task<Void, Never>?
    private var runningReason: TriggerReason?
    private var generation = 0
    private var hasNewSpeech = false
    private var lastRun = Date.distantPast
    private var quietUntil = Date.distantPast
    private var failures = 0

    /// How much of the conversation a request holds. The oldest lines go in steps, so that most requests begin
    /// exactly like the one before, and the service can charge its lower price for the part it has already read.
    static let transcriptWindow = 40
    static let windowStep = 20
    /// The end of what the last request held, to notice when nothing was added since.
    private var lastWords = ""
    /// Fast back-and-forth questions would otherwise cancel each other before any answer arrives.
    private static let shortestGap: TimeInterval = 3

    public init(
        meetingId: String,
        assistant: MeetingAssistant,
        instructions: String = "",
        userName: String = "User",
        questionPause: Duration = .milliseconds(350),
        now: @escaping () -> Date = { Date() },
        findMemory: @escaping @Sendable (String) async -> [MemoryPassage] = { _ in [] }
    ) {
        self.meetingId = meetingId
        self.assistant = assistant
        self.instructions = instructions
        self.userName = userName
        self.questionPause = questionPause
        self.now = now
        self.findMemory = findMemory
    }

    // MARK: - Input

    public func handleProvisionalSegment(_ segment: TranscriptSegment) {
        let isNew = provisional[segment.trackId]?.text != segment.text
        provisional[segment.trackId] = segment
        // The user needs help with what the others say, not with their own words.
        guard !segment.isFromUser else { return }
        if Self.isSubstantiveSpeech(segment.text) { hasNewSpeech = true }
        if isNew { waitForPause(in: segment) }
    }

    public func handleCommittedSegment(_ segment: TranscriptSegment) {
        provisional[segment.trackId] = nil
        transcript.append(segment)
        if transcript.count > Self.transcriptWindow + Self.windowStep {
            unnoted += transcript.prefix(Self.windowStep)
            transcript.removeFirst(Self.windowStep)
            updateNotes()
        }
        revision += 1
        guard !segment.isFromUser else { return }
        pauseTask?.cancel()

        let isQuestion = Self.detectQuestion(in: segment.text)
        if let early, early.id == segment.id {
            self.early = nil
            // The finished line often only adds punctuation. When a word changed, the answer may no longer fit.
            if Self.words(in: segment.text) != early.words, isQuestion, suggestsByItself { start(.question) }
            return
        }
        if isQuestion {
            startAutomatically(.question)
        } else if Self.detectDecision(in: segment.text) {
            startAutomatically(.decision)
        } else if Self.isSubstantiveSpeech(segment.text) {
            hasNewSpeech = true
            checkPeriodicCadence()
        }
    }

    /// Takes over what became known about finished lines: who said them, or what they mean in the user's language.
    func update(_ lines: [TranscriptSegment]) {
        for line in lines {
            if let index = transcript.firstIndex(where: { $0.id == line.id }) { transcript[index] = line }
            if let index = unnoted.firstIndex(where: { $0.id == line.id }) { unnoted[index] = line }
        }
    }

    func replace(_ id: String, with lines: [TranscriptSegment]) {
        if let index = transcript.firstIndex(where: { $0.id == id }) { transcript.replaceSubrange(index...index, with: lines) }
        if let index = unnoted.firstIndex(where: { $0.id == id }) { unnoted.replaceSubrange(index...index, with: lines) }
    }

    func remove(_ ids: [String]) {
        transcript.removeAll { ids.contains($0.id) }
        unnoted.removeAll { ids.contains($0.id) }
    }

    func renameSpeaker(_ label: String, to name: String) {
        for index in transcript.indices where transcript[index].speakerLabel == label { transcript[index].speakerLabel = name }
        for index in unnoted.indices where unnoted[index].speakerLabel == label { unnoted[index].speakerLabel = name }
        for (track, line) in provisional where line.speakerLabel == label { provisional[track]?.speakerLabel = name }
    }

    private func waitForPause(in segment: TranscriptSegment) {
        pauseTask?.cancel()
        pauseTask = nil
        guard Self.words(in: segment.text).count >= 4, Self.detectQuestion(in: segment.text) else { return }
        pauseTask = Task { [weak self, questionPause] in
            try? await Task.sleep(for: questionPause)
            guard !Task.isCancelled else { return }
            self?.answerEarly(segment)
        }
    }

    private func answerEarly(_ segment: TranscriptSegment) {
        let words = Self.words(in: segment.text)
        guard provisional[segment.trackId]?.id == segment.id, early?.id != segment.id || early?.words != words else { return }
        if startAutomatically(.question) { early = (segment.id, words) }
    }

    /// Keeps what was said earlier within reach without sending all of it every time. The lines wait when this fails.
    private func updateNotes() {
        guard notesTask == nil, !unnoted.isEmpty, !isOverLimit else { return }
        let lines = unnoted, before = notes, assistant = assistant
        notesTask = Task { [weak self] in
            let result = try? await assistant.updateNotes(before, adding: lines)
            guard let self, !Task.isCancelled else { return }
            self.notesTask = nil
            guard let result, !result.value.isEmpty else { return }
            self.notes = result.value
            let done = Set(lines.map(\.id))
            self.unnoted.removeAll { done.contains($0.id) }
            self.delegate?.assistance(self, didUse: result.usage)
        }
    }

    /// Call about once a second. Suggests again when enough has been said and enough time has passed.
    public func checkPeriodicCadence() {
        guard suggestsByItself, hasNewSpeech, now().timeIntervalSince(lastRun) >= evaluationCadenceSeconds else { return }
        // A finished line often only adds punctuation to the unfinished one that was already sent.
        guard Self.lastWords(in: spoken) != lastWords else {
            hasNewSpeech = false
            return
        }
        startAutomatically(.cadence)
    }

    /// The user asked for help, so this replaces whatever is running.
    public func requestImmediateHelp() {
        start(.shortcut)
    }

    /// Ends the work when the meeting stops.
    public func stop() {
        generation += 1
        task?.cancel()
        pauseTask?.cancel()
        notesTask?.cancel()
        notesTask = nil
        finishRun()
    }

    // MARK: - Work

    @discardableResult
    private func startAutomatically(_ reason: TriggerReason) -> Bool {
        guard suggestsByItself, now() >= quietUntil, now().timeIntervalSince(lastRun) >= Self.shortestGap else {
            hasNewSpeech = true
            return false
        }
        switch runningReason {
        case nil: break
        case .cadence where reason != .cadence: break
        default:
            hasNewSpeech = true
            return false
        }
        start(reason)
        return true
    }

    private func start(_ reason: TriggerReason) {
        let spoken = spoken
        generation += 1
        let current = generation
        task?.cancel()
        runningReason = reason
        lastRun = now()
        hasNewSpeech = false
        lastWords = Self.lastWords(in: spoken)
        delegate?.assistance(self, isWorking: true)

        let assistant = assistant
        let findMemory = findMemory
        let base = SuggestionRequest(
            meetingId: meetingId,
            contextRevision: revision,
            reason: reason,
            transcript: spoken,
            agenda: agenda,
            notes: notes,
            language: language,
            guidance: guidance,
            userName: userName
        )
        // The last few things said are what memory should be about. Notes are often in the user's own language, so a
        // translation of a line finds what the line itself can't.
        let query = spoken.suffix(4).flatMap { [$0.text, $0.translation].compactMap { $0 } }.joined(separator: " ")

        // Without live translation nothing else turns a foreign question into the words of the user's notes.
        let foreign = hasMemory ? spoken.suffix(2).filter { $0.translation == nil && Self.isForeign($0.text, to: ownLanguage) } : []
        let ownName = LanguageChoice.name(for: ownLanguage)

        task = Task { [weak self] in
            do {
                var request = base
                var query = query
                if !foreign.isEmpty, let translated = await Self.translate(foreign, into: ownName, with: assistant) {
                    query += " " + translated.value
                    if let self { self.delegate?.assistance(self, didUse: translated.usage) }
                }
                if !query.isEmpty { request.memory = await findMemory(query) }
                try Task.checkCancellation()
                let result = try await assistant.suggest(request) { [weak self] card in
                    await self?.showBeginning(card, generation: current)
                }
                self?.succeed(result, generation: current)
            } catch is CancellationError {
                // Whatever cancelled this has already taken over.
            } catch {
                self?.fail(error, generation: current)
            }
        }
    }

    private func showBeginning(_ card: SuggestionCard, generation: Int) {
        guard generation == self.generation else { return }
        delegate?.assistance(self, didSuggest: card)
    }

    private func succeed(_ result: Billed<SuggestionCard>, generation: Int) {
        // It was paid for even when it came too late to show.
        delegate?.assistance(self, didUse: result.usage)
        guard generation == self.generation else { return }
        failures = 0
        finishRun()
        delegate?.assistance(self, didSuggest: result.value)
    }

    private func fail(_ error: any Error, generation: Int) {
        guard generation == self.generation else { return }
        finishRun()
        failures += 1
        // These words never got an answer, so they may be sent again.
        lastWords = ""
        if (error as? LLMError)?.needsUser == true {
            quietUntil = .distantFuture
        } else {
            quietUntil = now().addingTimeInterval(min(120, 10 * pow(2, Double(failures - 1))))
        }
        delegate?.assistance(self, didFail: error.localizedDescription)
    }

    private func finishRun() {
        guard runningReason != nil else { return }
        runningReason = nil
        delegate?.assistance(self, isWorking: false)
    }

    /// What the user has written about this kind of meeting.
    public var guidance: String {
        var parts = [profile.text(for: userName), instructions]
        let others = speakerProfiles.filter { $0.name.caseInsensitiveCompare(userName) != .orderedSame && !$0.aliases.contains("You") }
        if !others.isEmpty {
            parts.append("People who may be in the meeting:\n" + others.map { profile in
                let role = [profile.roleOrTitle, profile.organization].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                let notes = profile.notesOrContext ?? ""
                return "- \(profile.name)" + (role.isEmpty ? "" : " (\(role))") + (notes.isEmpty ? "" : ": \(notes)")
            }.joined(separator: "\n"))
        }
        if !vocabulary.isEmpty {
            parts.append("Terms and how to spell them:\n" + vocabulary.map { item in
                let sound = item.soundsLike ?? ""
                return "- \(item.phrase)" + (sound.isEmpty ? "" : " (sounds like \(sound))")
            }.joined(separator: "\n"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Short or mixed text is taken as the user's own language, because a wrong guess costs time in every answer.
    nonisolated static func isForeign(_ text: String, to own: String) -> Bool {
        guard text.count >= 16 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8 else { return false }
        return best.key.rawValue.prefix(2) != own.prefix(2)
    }

    /// Someone waits for the answer, so a slow translation is left out.
    nonisolated private static func translate(
        _ lines: [TranscriptSegment], into language: String, with assistant: MeetingAssistant, within limit: Duration = .milliseconds(1_500)
    ) async -> Billed<String>? {
        await withTaskGroup(of: Billed<String>?.self) { group in
            group.addTask {
                guard let result = try? await assistant.translate(lines, into: language, quickly: true) else { return nil }
                return Billed(value: lines.compactMap { result.value[$0.id] }.joined(separator: " "), usage: result.usage)
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: - What was said

    /// The finished lines, then the unfinished ones.
    private var spoken: [TranscriptSegment] {
        transcript + provisional.values.filter { !$0.text.isEmpty }.sorted { $0.startOffsetMs < $1.startOffsetMs }
    }

    nonisolated static func lastWords(in segments: [TranscriptSegment]) -> String {
        segments.suffix(8).flatMap { $0.text.lowercased().split { !$0.isLetter && !$0.isNumber } }
            .suffix(40).joined(separator: " ")
    }

    nonisolated static func words(in text: String) -> [Substring] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }
    }

    nonisolated public static func detectQuestion(in text: String) -> Bool {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Latin, Chinese and Japanese, and Arabic. The transcription services write these.
        if let last = spoken.last, "?？؟".contains(last) { return true }
        return questionOpenings.contains { spoken.hasPrefix($0) }
    }

    /// For services that leave the question mark out. Only openings that seldom begin a statement.
    nonisolated private static let questionOpenings = [
        // English
        "what ", "what's ", "how ", "why ", "when ", "where ", "who ", "which ", "can you ", "could you ",
        "should we ", "is there ", "are we ", "do we ", "do you ", "would you ", "have you ",
        // German
        "was ist ", "was sind ", "wie ", "warum ", "wieso ", "wer ", "welche ", "können wir ", "können sie ", "kannst du ",
        "gibt es ", "haben wir ", "haben sie ", "sollen wir ",
        // French
        "est-ce ", "qu'est-ce ", "pourquoi ", "comment ", "combien ", "pouvez-vous ", "peux-tu ", "avez-vous ",
        // Spanish and Portuguese
        "¿", "qué ", "por qué ", "cómo ", "cuándo ", "cuánto ", "dónde ", "quién ", "por que ", "quando ", "quanto ", "podemos ",
        // Italian and Dutch
        "perché ", "come mai ", "quando ", "potete ", "wat ", "hoe ", "waarom ", "wanneer ", "kunnen we ", "kun je "
    ]

    nonisolated public static func detectDecision(in text: String) -> Bool {
        let spoken = text.lowercased()
        let phrases = [
            "we decided", "let's agree", "i agree", "we will go with", "we'll go with", "action item",
            "i will handle", "i'll handle", "let's commit to", "the plan is",
            "wir haben entschieden", "wir machen das so", "einverstanden", "on a décidé", "nous avons décidé", "d'accord, on",
            "hemos decidido", "de acuerdo, vamos", "decidimos", "abbiamo deciso", "we hebben besloten"
        ]
        return phrases.contains { spoken.contains($0) }
    }

    nonisolated public static func isSubstantiveSpeech(_ text: String) -> Bool {
        let words = text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        if words.count >= 4 { return true }
        let fillers: Set = [
            "yeah", "yes", "no", "nah", "okay", "ok", "cool", "right", "uh-huh", "got", "it", "yep", "sure",
            "thanks", "thank", "you", "hello", "hi", "bye", "um", "uh"
        ]
        return words.contains { !fillers.contains($0) }
    }
}
