import Foundation

public enum LLMError: LocalizedError, Equatable {
    case missingKey(LLMProviderType)
    case missingModel
    case notAllowed(LLMProviderType, space: String)
    case invalidEndpoint(String)
    case refusedKey(LLMProviderType)
    /// The key is valid, but this request isn't allowed: a spending limit, a rule of the account, or blocked content.
    case notPermitted(LLMProviderType, detail: String)
    case outOfCredit(LLMProviderType)
    case rateLimited(LLMProviderType)
    case unknownModel(String)
    case service(status: Int, detail: String)
    case unreachable(String)
    case declined
    case truncated
    case unreadableAnswer
    case nothingSaid

    public var errorDescription: String? {
        switch self {
        case .missingKey(let provider): "Add your \(provider.displayName) API key in Settings to get suggestions."
        case .missingModel: "Choose a model in Settings."
        case .notAllowed(let provider, let space): "\(space) doesn't allow \(provider.displayName). Change that in Settings, Spaces."
        case .invalidEndpoint(let address): "\(address) can't be used. Use https, or http for a server on this Mac."
        case .refusedKey(let provider): "\(provider.displayName) doesn't accept this API key. Copy the whole key again, or make a new one."
        case .notPermitted(let provider, let detail):
            detail.isEmpty
                ? "\(provider.displayName) blocked this request. Check the limits of your key and account there."
                : "\(provider.displayName) blocked this request: \(detail)"
        case .outOfCredit(let provider): "Your \(provider.displayName) credit has run out."
        case .rateLimited(let provider): "\(provider.displayName) is limiting requests. Sidebrief will try again shortly."
        case .unknownModel(let model): "The model \(model) isn't available. Choose another in Settings."
        case .service(let status, let detail):
            detail.isEmpty ? "The AI service answered with error \(status)." : "The AI service answered with error \(status): \(detail)"
        case .unreachable(let detail): "The AI service couldn't be reached. \(detail)"
        case .declined: "The model declined to answer."
        case .truncated: "The answer was cut off. Try again."
        case .unreadableAnswer: "The model's answer couldn't be read. Try again."
        case .nothingSaid: "Nothing has been said yet."
        }
    }

    /// True when asking again can't work until the user changes something.
    public var needsUser: Bool {
        switch self {
        case .missingKey, .missingModel, .notAllowed, .invalidEndpoint, .refusedKey, .outOfCredit, .unknownModel: true
        default: false
        }
    }
}

public struct LLMUsage: Sendable, Equatable {
    public var promptTokens: Int
    public var completionTokens: Int
    /// The price the service reported, or one worked out from the price list. Nil when neither is known.
    public var costUSD: Double?
}

struct LLMMessage: Sendable, Equatable {
    enum Role: String, Sendable {
        case user
        case assistant
    }

    let role: Role
    let text: String
    /// Text before `text` that the next request in the series repeats word for word.
    var stable: [String] = []
}

/// A JSON schema that the answer has to match, kept as text so that it can be a constant.
struct LLMSchema: Sendable {
    let name: String
    let json: String
}

struct LLMReply: Sendable {
    let text: String
    let usage: LLMUsage
}

/// Sends one request to a chat model and turns every failure into an `LLMError`.
struct LLMClient: Sendable {
    let provider: LLMProviderType
    let apiKey: String
    let customEndpoint: String
    /// The name of the space, when the space doesn't allow this provider.
    var blockedBySpace: String?
    var session: URLSession = .shared

    static let defaultCustomEndpoint = "http://localhost:11434/v1/chat/completions"

    /// - Parameter onText: Gets the text so far each time more arrives. Without it the answer comes in one piece.
    func complete(
        model: String,
        system: String,
        messages: [LLMMessage],
        schema: LLMSchema? = nil,
        maxTokens: Int,
        timeout: TimeInterval,
        series: String? = nil,
        onText: (@Sendable (String) async -> Void)? = nil
    ) async throws -> LLMReply {
        let request = try makeRequest(
            model: model, system: system, messages: messages, schema: schema,
            maxTokens: maxTokens, timeout: timeout, series: series, streams: onText != nil
        )

        let json: [String: Any]
        let response: URLResponse
        do {
            if let onText {
                let bytes: URLSession.AsyncBytes
                (bytes, response) = try await session.bytes(for: request)
                var stream = LLMStream()
                for try await line in bytes.lines {
                    if stream.read(line) { await onText(stream.text) }
                    if stream.isDone { break }
                }
                try Task.checkCancellation()
                json = stream.json
            } else {
                let data: Data
                (data, response) = try await session.data(for: request)
                json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw LLMError.unreachable(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // OpenRouter can report a provider's failure inside a 200 answer.
        guard (200...299).contains(status), json["error"] == nil else {
            throw failure(status: Self.errorCode(in: json) ?? status, detail: Self.errorDetail(in: json), model: model)
        }
        return try Self.reply(from: json, model: model)
    }

    // MARK: - Request

    /// - Parameter series: Names requests that begin alike, such as one meeting's suggestions. Claude reads the repeated
    ///   part at a small share of the price when it is marked. Other services notice repeats by themselves.
    func makeRequest(
        model: String,
        system: String,
        messages: [LLMMessage],
        schema: LLMSchema?,
        maxTokens: Int,
        timeout: TimeInterval,
        series: String? = nil,
        streams: Bool = false
    ) throws -> URLRequest {
        if let blockedBySpace { throw LLMError.notAllowed(provider, space: blockedBySpace) }
        guard !model.isEmpty else { throw LLMError.missingModel }
        if apiKey.isEmpty, provider != .custom { throw LLMError.missingKey(provider) }

        var request = URLRequest(url: try endpoint(), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let isClaude = provider == .anthropic || (provider == .openrouter && model.hasPrefix("anthropic/"))
        let marksRepeats = isClaude && series != nil
        let conversation = messages.map { message -> [String: Any] in
            guard marksRepeats, !message.stable.isEmpty else {
                return ["role": message.role.rawValue, "content": message.stable.joined() + message.text]
            }
            var parts = message.stable.map(Self.part)
            parts[parts.count - 1] = Self.repeated(message.stable[parts.count - 1])
            return ["role": message.role.rawValue, "content": parts + [Self.part(message.text)]]
        }
        let instructions: Any = marksRepeats ? [Self.repeated(system)] : system
        // No temperature: current Claude and GPT models refuse the request when it is set.
        var body: [String: Any] = ["model": model]
        if streams { body["stream"] = true }

        if provider == .anthropic {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = instructions
            body["messages"] = conversation
            body["max_tokens"] = maxTokens
            var output: [String: Any] = ["effort": "low"]
            if schema != nil { output["format"] = ["type": "json_schema", "schema": Self.schemaPlace] }
            body["output_config"] = output
        } else {
            if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            body["messages"] = [["role": "system", "content": instructions] as [String: Any]] + conversation
            if streams { body["stream_options"] = ["include_usage": true] }
            body[provider == .openai ? "max_completion_tokens" : "max_tokens"] = maxTokens
            if let schema {
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": ["name": schema.name, "strict": true, "schema": Self.schemaPlace]
                ] as [String: Any]
            }
            if provider == .openrouter {
                request.setValue("Sidebrief", forHTTPHeaderField: "X-Title")
                body["reasoning"] = ["effort": "low"]
                // Keeps the series at one provider, because each has its own memory of what it read.
                if let series { body["session_id"] = series }
            }
        }
        // The same input has to give the same bytes, or the service can't recognize a repeat. The schema goes in as it is
        // written, because models answer in its order. Quotes inside a text are escaped, so only the real place matches.
        var json = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        if let schema {
            json = Data(
                String(decoding: json, as: UTF8.self)
                    .replacingOccurrences(of: "\"\(Self.schemaPlace)\"", with: schema.json).utf8
            )
        }
        request.httpBody = json
        return request
    }

    private static let schemaPlace = "<schema goes here>"

    private static func part(_ text: String) -> [String: Any] { ["type": "text", "text": text] }

    /// Everything up to the end of this part is what a later request repeats.
    private static func repeated(_ text: String) -> [String: Any] {
        part(text).merging(["cache_control": ["type": "ephemeral"]]) { $1 }
    }

    private func endpoint() throws -> URL {
        switch provider {
        case .openrouter: return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        case .openai: return URL(string: "https://api.openai.com/v1/chat/completions")!
        case .anthropic: return URL(string: "https://api.anthropic.com/v1/messages")!
        case .custom:
            let typed = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = typed.isEmpty ? Self.defaultCustomEndpoint : typed
            guard let url = URL(string: address), url.isSafeServiceAddress else {
                throw LLMError.invalidEndpoint(address)
            }
            return url
        }
    }

    // MARK: - Answer

    private func failure(status: Int, detail: String, model: String) -> LLMError {
        switch status {
        case 401: .refusedKey(provider)
        case 403: .notPermitted(provider, detail: detail)
        case 402: .outOfCredit(provider)
        case 404: .unknownModel(model)
        case 429: .rateLimited(provider)
        default: .service(status: status, detail: detail)
        }
    }

    static func reply(from json: [String: Any], model: String) throws -> LLMReply {
        let choice = (json["choices"] as? [[String: Any]])?.first
        let stop = choice?["finish_reason"] as? String ?? json["stop_reason"] as? String
        switch stop {
        case "refusal", "content_filter": throw LLMError.declined
        case "length", "max_tokens": throw LLMError.truncated
        case "schema_enforcement_failed", "error": throw LLMError.unreadableAnswer
        default: break
        }

        // Anthropic can put thinking before the answer, so take the last text block.
        let blocks = json["content"] as? [[String: Any]] ?? []
        let text = (choice?["message"] as? [String: Any])?["content"] as? String
            ?? blocks.last { $0["type"] as? String == "text" }?["text"] as? String
        guard let text, !text.isEmpty else { throw LLMError.unreadableAnswer }

        let usage = json["usage"] as? [String: Any] ?? [:]
        // Anthropic counts the repeated part apart from the rest. OpenRouter and OpenAI include it.
        let repeated = usage["cache_read_input_tokens"] as? Int ?? 0
        let remembered = usage["cache_creation_input_tokens"] as? Int ?? 0
        let prompt = usage["prompt_tokens"] as? Int ?? (usage["input_tokens"] as? Int ?? 0) + repeated + remembered
        let completion = usage["completion_tokens"] as? Int ?? usage["output_tokens"] as? Int ?? 0
        let cost = usage["cost"] as? Double
            ?? ModelCatalog.cost(
                model: model, promptTokens: prompt, completionTokens: completion,
                repeatedTokens: repeated, rememberedTokens: remembered
            )
        return LLMReply(
            text: text,
            usage: LLMUsage(promptTokens: prompt, completionTokens: completion, costUSD: cost)
        )
    }

    private static func errorCode(in json: [String: Any]) -> Int? {
        (json["error"] as? [String: Any])?["code"] as? Int
    }

    private static func errorDetail(in json: [String: Any]) -> String {
        let error = json["error"]
        let message = (error as? [String: Any])?["message"] as? String ?? error as? String ?? ""
        return String(CredentialRedactor.redact(message).prefix(200))
    }
}
