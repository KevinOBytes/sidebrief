import Foundation

@MainActor
public protocol AssistanceCoordinatorDelegate: AnyObject {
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
    public var evaluationCadenceSeconds: TimeInterval = 10
    public var assistant: MeetingAssistant {
        // New settings can fix whatever stopped the automatic suggestions.
        didSet { quietUntil = .distantPast }
    }

    private let findMemory: @Sendable (String) async -> [MemoryPassage]
    private let now: () -> Date
    public private(set) var transcript: [TranscriptSegment] = []
    private var provisional: [String: TranscriptSegment] = [:]
    private var revision = 0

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
        now: @escaping () -> Date = { Date() },
        findMemory: @escaping @Sendable (String) async -> [MemoryPassage] = { _ in [] }
    ) {
        self.meetingId = meetingId
        self.assistant = assistant
        self.instructions = instructions
        self.userName = userName
        self.now = now
        self.findMemory = findMemory
    }

    // MARK: - Input

    public func handleProvisionalSegment(_ segment: TranscriptSegment) {
        provisional[segment.trackId] = segment
        if Self.isSubstantiveSpeech(segment.text) { hasNewSpeech = true }
    }

    public func handleCommittedSegment(_ segment: TranscriptSegment) {
        provisional[segment.trackId] = nil
        transcript.append(segment)
        if transcript.count > Self.transcriptWindow + Self.windowStep { transcript.removeFirst(Self.windowStep) }
        revision += 1

        if Self.detectQuestion(in: segment.text) {
            startAutomatically(.question)
        } else if Self.detectDecision(in: segment.text) {
            startAutomatically(.decision)
        } else if Self.isSubstantiveSpeech(segment.text) {
            hasNewSpeech = true
            checkPeriodicCadence()
        }
    }

    /// Call about once a second. Suggests again when enough has been said and enough time has passed.
    public func checkPeriodicCadence() {
        guard hasNewSpeech, now().timeIntervalSince(lastRun) >= evaluationCadenceSeconds else { return }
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
        finishRun()
    }

    // MARK: - Work

    private func startAutomatically(_ reason: TriggerReason) {
        guard now() >= quietUntil, now().timeIntervalSince(lastRun) >= Self.shortestGap else {
            hasNewSpeech = true
            return
        }
        switch runningReason {
        case nil: break
        case .cadence where reason != .cadence: break
        default:
            hasNewSpeech = true
            return
        }
        start(reason)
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
            guidance: guidance,
            userName: userName
        )
        // The last few things said are what memory should be about.
        let query = spoken.suffix(4).map(\.text).joined(separator: " ")

        task = Task { [weak self] in
            do {
                var request = base
                if !query.isEmpty { request.memory = await findMemory(query) }
                try Task.checkCancellation()
                let result = try await assistant.suggest(request)
                self?.succeed(result, generation: current)
            } catch is CancellationError {
                // Whatever cancelled this has already taken over.
            } catch {
                self?.fail(error, generation: current)
            }
        }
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
        var parts = [instructions]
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

    // MARK: - What was said

    /// The finished lines, then the unfinished ones.
    private var spoken: [TranscriptSegment] {
        transcript + provisional.values.filter { !$0.text.isEmpty }.sorted { $0.startOffsetMs < $1.startOffsetMs }
    }

    nonisolated static func lastWords(in segments: [TranscriptSegment]) -> String {
        segments.suffix(8).flatMap { $0.text.lowercased().split { !$0.isLetter && !$0.isNumber } }
            .suffix(40).joined(separator: " ")
    }

    nonisolated public static func detectQuestion(in text: String) -> Bool {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if spoken.hasSuffix("?") { return true }
        let openings = [
            "what ", "what's ", "how ", "why ", "when ", "where ", "who ", "which ", "can you ", "could you ",
            "should we ", "is there ", "are we ", "do we ", "do you ", "would you ", "have you "
        ]
        return openings.contains { spoken.hasPrefix($0) }
    }

    nonisolated public static func detectDecision(in text: String) -> Bool {
        let spoken = text.lowercased()
        let phrases = [
            "we decided", "let's agree", "i agree", "we will go with", "we'll go with", "action item",
            "i will handle", "i'll handle", "let's commit to", "the plan is"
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
