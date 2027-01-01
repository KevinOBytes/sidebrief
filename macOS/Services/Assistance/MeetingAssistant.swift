import Foundation

/// Everything a suggestion is based on.
public struct SuggestionRequest: Sendable {
    public var meetingId: String
    public var contextRevision: Int
    public var reason: TriggerReason
    public var transcript: [TranscriptSegment]
    public var memory: [MemoryPassage]
    /// The plan for the meeting. It can come from an invitation.
    public var agenda: String
    /// Notes on what was said before the transcript begins.
    public var notes: String
    /// The user's own language, when translation is on.
    public var language: String?
    /// The user's profile, the space's instructions, participants and vocabulary, all written by the user.
    public var guidance: String
    public var userName: String

    public init(
        meetingId: String,
        contextRevision: Int = 0,
        reason: TriggerReason,
        transcript: [TranscriptSegment],
        memory: [MemoryPassage] = [],
        agenda: String = "",
        notes: String = "",
        language: String? = nil,
        guidance: String = "",
        userName: String = "User"
    ) {
        self.meetingId = meetingId
        self.contextRevision = contextRevision
        self.reason = reason
        self.transcript = transcript
        self.memory = memory
        self.agenda = agenda
        self.notes = notes
        self.language = language
        self.guidance = guidance
        self.userName = userName
    }
}

/// A result together with what it cost.
public struct Billed<Value: Sendable>: Sendable {
    public let value: Value
    public let usage: LLMUsage
}

/// The questions the app asks a language model during and after a meeting.
public struct MeetingAssistant: Sendable {
    public let provider: LLMProviderType
    /// For suggestions, questions and translation, where a quick answer matters.
    public let liveModel: String
    /// For the suggestions that come by themselves while people talk, which are most of the requests.
    public let automaticModel: String
    /// For the summary after the meeting.
    public let summaryModel: String
    private let client: LLMClient

    public init(
        provider: LLMProviderType,
        apiKey: String,
        customEndpoint: String = "",
        liveModel: String,
        summaryModel: String,
        automaticModel: String? = nil,
        blockedBySpace: String? = nil,
        session: URLSession = .shared
    ) {
        self.provider = provider
        self.liveModel = liveModel
        self.summaryModel = summaryModel
        self.automaticModel = automaticModel ?? liveModel
        self.client = LLMClient(
            provider: provider, apiKey: apiKey, customEndpoint: customEndpoint,
            blockedBySpace: blockedBySpace, session: session
        )
    }

    /// - Parameter onFirst: Gets the card with its main response as soon as that is written and its quotes are checked.
    ///   The result is the same card with the alternatives and follow-up questions.
    public func suggest(
        _ request: SuggestionRequest, onFirst: (@Sendable (SuggestionCard) async -> Void)? = nil
    ) async throws -> Billed<SuggestionCard> {
        guard !request.transcript.isEmpty else { throw LLMError.nothingSaid }
        let startedAt = ContinuousClock.now
        let model = request.reason == .cadence ? automaticModel : liveModel
        let id = UUID().uuidString
        @Sendable func milliseconds() -> Int64 {
            let elapsed = (ContinuousClock.now - startedAt).components
            return elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        }
        let first = FirstTime()
        let onText: (@Sendable (String) async -> Void)? = onFirst.map { onFirst in
            { @Sendable text in
                guard await !first.isOver, let answer = SuggestionAnswer.beginning(of: text) else { return }
                await first.end()
                await onFirst(answer.card(id: id, for: request, model: model, latencyMs: milliseconds(), usage: nil))
            }
        }
        let reply = try await client.complete(
            model: model,
            system: MeetingPrompts.suggestionSystem(
                userName: request.userName, guidance: request.guidance, language: request.language
            ),
            messages: [MeetingPrompts.suggestion(request)],
            schema: SuggestionAnswer.schema,
            maxTokens: 4_000,
            timeout: 30,
            series: request.meetingId,
            onText: onText
        )
        let answer = try Self.decode(SuggestionAnswer.self, from: reply.text)
        let card = answer.card(id: id, for: request, model: model, latencyMs: milliseconds(), usage: reply.usage)
        return Billed(value: card, usage: reply.usage)
    }

    private actor FirstTime {
        private(set) var isOver = false
        func end() { isOver = true }
    }

    /// Answers a question about the meeting. `history` ends with the question.
    /// - Parameter onText: Gets the answer so far while it is being written.
    public func answer(
        history: [ChatMessage],
        transcript: [TranscriptSegment],
        memory: [MemoryPassage],
        agenda: String = "",
        guidance: String,
        onText: (@Sendable (String) async -> Void)? = nil
    ) async throws -> Billed<String> {
        guard let question = history.last, question.sender == .user else { throw LLMError.unreadableAnswer }
        var messages = history.dropLast().suffix(10).map {
            LLMMessage(role: $0.sender == .user ? .user : .assistant, text: $0.text)
        }
        // A conversation has to open with the user.
        while messages.first?.role == .assistant { messages.removeFirst() }
        messages.append(LLMMessage(
            role: .user,
            text: MeetingPrompts.question(question.text, transcript: transcript, memory: memory, agenda: agenda)
        ))
        let reply = try await client.complete(
            model: liveModel,
            system: MeetingPrompts.questionSystem(guidance: guidance),
            messages: messages,
            maxTokens: 4_000,
            timeout: 60,
            onText: onText
        )
        return Billed(value: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), usage: reply.usage)
    }

    /// Brings the notes on the earlier part of a meeting up to date with the lines that follow it.
    func updateNotes(_ notes: String, adding lines: [TranscriptSegment]) async throws -> Billed<String> {
        let reply = try await client.complete(
            model: automaticModel,
            system: MeetingPrompts.notesSystem,
            messages: [LLMMessage(role: .user, text: MeetingPrompts.notes(notes, adding: lines))],
            maxTokens: 2_000,
            timeout: 60
        )
        return Billed(value: String(reply.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000)), usage: reply.usage)
    }

    /// Translates segments and returns the text by segment ID. Segments already in the language are left out.
    /// - Parameter quickly: Uses the cheaper model, for a line that isn't finished or that is only searched for.
    public func translate(_ segments: [TranscriptSegment], into language: String, quickly: Bool = false) async throws -> Billed<[String: String]> {
        let reply = try await client.complete(
            model: quickly ? automaticModel : liveModel,
            system: MeetingPrompts.translationSystem(language: language),
            messages: [LLMMessage(role: .user, text: MeetingPrompts.lines(segments))],
            schema: TranslationAnswer.schema,
            maxTokens: 6_000,
            timeout: 30
        )
        let answer = try Self.decode(TranslationAnswer.self, from: reply.text)
        var translations: [String: String] = [:]
        for line in answer.lines {
            guard segments.indices.contains(line.number - 1),
                  let text = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text != segments[line.number - 1].text else { continue }
            translations[segments[line.number - 1].id] = text
        }
        return Billed(value: translations, usage: reply.usage)
    }

    public func summarize(
        meetingId: String, transcript: [TranscriptSegment], agenda: String, guidance: String = ""
    ) async throws -> Billed<MeetingSummary> {
        guard !transcript.isEmpty else { throw LLMError.nothingSaid }
        let reply = try await client.complete(
            model: summaryModel,
            system: MeetingPrompts.summarySystem(guidance: guidance),
            messages: [LLMMessage(role: .user, text: MeetingPrompts.summary(transcript, agenda: agenda))],
            schema: SummaryAnswer.schema,
            maxTokens: 16_000,
            timeout: 180
        )
        let answer = try Self.decode(SummaryAnswer.self, from: reply.text)
        return Billed(value: answer.summary(meetingId: meetingId, transcript: transcript), usage: reply.usage)
    }

    static func decode<Answer: Decodable>(_ type: Answer.Type, from text: String) throws -> Answer {
        guard let json = jsonObject(in: text), let answer = try? JSONDecoder().decode(type, from: Data(json.utf8)) else {
            throw LLMError.unreadableAnswer
        }
        return answer
    }

    /// Models without structured output can wrap the JSON in thinking, fences or chat.
    static func jsonObject(in text: String) -> String? {
        var rest = Substring(text)
        if let thinking = rest.range(of: "</think>") { rest = rest[thinking.upperBound...] }
        guard let first = rest.firstIndex(of: "{"), let last = rest.lastIndex(of: "}"), first < last else { return nil }
        return String(rest[first...last])
    }
}
