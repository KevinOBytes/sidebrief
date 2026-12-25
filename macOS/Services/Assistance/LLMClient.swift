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

    func complete(
        model: String,
        system: String,
        messages: [LLMMessage],
        schema: LLMSchema? = nil,
        maxTokens: Int,
        timeout: TimeInterval
    ) async throws -> LLMReply {
        let request = try makeRequest(
            model: model, system: system, messages: messages,
            schema: schema, maxTokens: maxTokens, timeout: timeout
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw LLMError.unreachable(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        // OpenRouter can report a provider's failure inside a 200 answer.
        guard (200...299).contains(status), json["error"] == nil else {
            throw failure(status: Self.errorCode(in: json) ?? status, detail: Self.errorDetail(in: json), model: model)
        }
        return try Self.reply(from: json, model: model)
    }

    // MARK: - Request

    func makeRequest(
        model: String,
        system: String,
        messages: [LLMMessage],
        schema: LLMSchema?,
        maxTokens: Int,
        timeout: TimeInterval
    ) throws -> URLRequest {
        if let blockedBySpace { throw LLMError.notAllowed(provider, space: blockedBySpace) }
        guard !model.isEmpty else { throw LLMError.missingModel }
        if apiKey.isEmpty, provider != .custom { throw LLMError.missingKey(provider) }

        var request = URLRequest(url: try endpoint(), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let schemaObject = try schema.map { try JSONSerialization.jsonObject(with: Data($0.json.utf8)) }
        let conversation = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        // No temperature: current Claude and GPT models refuse the request when it is set.
        var body: [String: Any] = ["model": model]

        if provider == .anthropic {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = system
            body["messages"] = conversation
            body["max_tokens"] = maxTokens
            var output: [String: Any] = ["effort": "low"]
            if let schemaObject { output["format"] = ["type": "json_schema", "schema": schemaObject] }
            body["output_config"] = output
        } else {
            if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            body["messages"] = [["role": "system", "content": system]] + conversation
            body[provider == .openai ? "max_completion_tokens" : "max_tokens"] = maxTokens
            if let schema, let schemaObject {
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": ["name": schema.name, "strict": true, "schema": schemaObject]
                ] as [String: Any]
            }
            if provider == .openrouter {
                request.setValue("Sidebrief", forHTTPHeaderField: "X-Title")
                body["reasoning"] = ["effort": "low"]
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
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
        let prompt = usage["prompt_tokens"] as? Int ?? usage["input_tokens"] as? Int ?? 0
        let completion = usage["completion_tokens"] as? Int ?? usage["output_tokens"] as? Int ?? 0
        let cost = usage["cost"] as? Double
            ?? ModelCatalog.cost(model: model, promptTokens: prompt, completionTokens: completion)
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
