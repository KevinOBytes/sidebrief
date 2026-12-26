import Foundation

/// Everything a suggestion is based on.
public struct SuggestionRequest: Sendable {
    public var meetingId: String
    public var contextRevision: Int
    public var reason: TriggerReason
    public var transcript: [TranscriptSegment]
    public var memory: [MemoryPassage]
    /// The space's instructions, participants and vocabulary, all written by the user.
    public var guidance: String
    public var userName: String

    public init(
        meetingId: String,
        contextRevision: Int = 0,
        reason: TriggerReason,
        transcript: [TranscriptSegment],
        memory: [MemoryPassage] = [],
        guidance: String = "",
        userName: String = "User"
    ) {
        self.meetingId = meetingId
        self.contextRevision = contextRevision
        self.reason = reason
        self.transcript = transcript
        self.memory = memory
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

    public func suggest(_ request: SuggestionRequest) async throws -> Billed<SuggestionCard> {
        guard !request.transcript.isEmpty else { throw LLMError.nothingSaid }
        let startedAt = ContinuousClock.now
        let model = request.reason == .cadence ? automaticModel : liveModel
        let reply = try await client.complete(
            model: model,
            system: MeetingPrompts.suggestionSystem(userName: request.userName, guidance: request.guidance),
            messages: [MeetingPrompts.suggestion(request)],
            schema: SuggestionAnswer.schema,
            maxTokens: 4_000,
            timeout: 30,
            series: request.meetingId
        )
        let answer = try Self.decode(SuggestionAnswer.self, from: reply.text)
        let elapsed = (ContinuousClock.now - startedAt).components
        let card = answer.card(
            for: request,
            model: model,
            latencyMs: elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000,
            usage: reply.usage
        )
        return Billed(value: card, usage: reply.usage)
    }

    /// Answers a question about the meeting. `history` ends with the question.
    public func answer(
        history: [ChatMessage],
        transcript: [TranscriptSegment],
        memory: [MemoryPassage],
        guidance: String
    ) async throws -> Billed<String> {
        guard let question = history.last, question.sender == .user else { throw LLMError.unreadableAnswer }
        var messages = history.dropLast().suffix(10).map {
            LLMMessage(role: $0.sender == .user ? .user : .assistant, text: $0.text)
        }
        // A conversation has to open with the user.
        while messages.first?.role == .assistant { messages.removeFirst() }
        messages.append(LLMMessage(
            role: .user,
            text: MeetingPrompts.question(question.text, transcript: transcript, memory: memory)
        ))
        let reply = try await client.complete(
            model: liveModel,
            system: MeetingPrompts.questionSystem(guidance: guidance),
            messages: messages,
            maxTokens: 4_000,
            timeout: 60
        )
        return Billed(value: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), usage: reply.usage)
    }

    /// Translates segments and returns the text by segment ID. Segments already in the language are left out.
    public func translate(_ segments: [TranscriptSegment], into language: String) async throws -> Billed<[String: String]> {
        let reply = try await client.complete(
            model: liveModel,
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

    public func summarize(meetingId: String, transcript: [TranscriptSegment], agenda: String) async throws -> Billed<MeetingSummary> {
        guard !transcript.isEmpty else { throw LLMError.nothingSaid }
        let reply = try await client.complete(
            model: summaryModel,
            system: MeetingPrompts.summarySystem,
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
