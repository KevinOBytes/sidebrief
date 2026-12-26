import Foundation

public enum LLMProviderType: String, CaseIterable, Identifiable, Codable, Sendable {
    case openrouter
    case anthropic
    case openai
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openrouter: "OpenRouter"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .custom: "Your own server"
        }
    }
}

/// A model the app offers by name. Any other model ID can be typed in.
public struct ModelChoice: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    /// US dollars for a million tokens, from the providers' price lists on 23 December 2026.
    public let inputPrice: Double
    public let outputPrice: Double
}

public enum ModelCatalog {
    public static func choices(for provider: LLMProviderType) -> [ModelChoice] {
        switch provider {
        case .openrouter: openRouter
        case .anthropic: anthropic
        case .openai: openAI
        case .custom: []
        }
    }

    public static func defaultModel(for provider: LLMProviderType) -> String {
        switch provider {
        case .openrouter: "anthropic/claude-sonnet-5.6"
        case .anthropic: "claude-sonnet-5-6"
        case .openai: "gpt-6.2-sol"
        case .custom: ""
        }
    }

    /// The price of an answer, or nil for a model whose price isn't known.
    public static func cost(model: String, promptTokens: Int, completionTokens: Int) -> Double? {
        guard let choice = (openRouter + anthropic + openAI).first(where: { $0.id == model }) else { return nil }
        return (Double(promptTokens) * choice.inputPrice + Double(completionTokens) * choice.outputPrice) / 1_000_000
    }

    private static let openRouter = [
        ModelChoice(id: "anthropic/claude-sonnet-5.6", name: "Claude Sonnet 5.6", inputPrice: 2, outputPrice: 10),
        ModelChoice(id: "anthropic/claude-opus-5.6", name: "Claude Opus 5.6", inputPrice: 4, outputPrice: 20),
        ModelChoice(id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", inputPrice: 0.1, outputPrice: 0.5),
        ModelChoice(id: "openai/gpt-6.2-sol", name: "GPT-6.2 Sol", inputPrice: 2, outputPrice: 10),
        ModelChoice(id: "openai/gpt-6.1-terra", name: "GPT-6.1 Terra", inputPrice: 1, outputPrice: 5),
        ModelChoice(id: "openai/gpt-6-luna", name: "GPT-6 Luna", inputPrice: 0.1, outputPrice: 0.5),
        ModelChoice(id: "google/gemini-4-hydrogen", name: "Gemini 4 Hydrogen", inputPrice: 1.5, outputPrice: 7.5)
    ]

    private static let anthropic = [
        ModelChoice(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", inputPrice: 2, outputPrice: 10),
        ModelChoice(id: "claude-opus-5-6", name: "Claude Opus 5.6", inputPrice: 4, outputPrice: 20),
        ModelChoice(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", inputPrice: 0.1, outputPrice: 0.5)
    ]

    private static let openAI = [
        ModelChoice(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", inputPrice: 2, outputPrice: 10),
        ModelChoice(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", inputPrice: 1, outputPrice: 5),
        ModelChoice(id: "gpt-6-luna", name: "GPT-6 Luna", inputPrice: 0.1, outputPrice: 0.5)
    ]
}
