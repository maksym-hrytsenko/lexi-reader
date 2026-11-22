import Foundation

/// Claude models offered in settings, with list prices (USD per 1M tokens) for estimates.
public struct ClaudeModel: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    /// Supports the server-side refusal fallback (`fallbacks: "default"`).
    public var supportsFallback: Bool

    public static let opus = ClaudeModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", input: 4, output: 20, cacheRead: 0.20, supportsFallback: true)
    public static let sonnet = ClaudeModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", input: 2, output: 10, cacheRead: 0.10, supportsFallback: true)
    public static let haiku = ClaudeModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", input: 0.10, output: 0.50, cacheRead: 0.01, supportsFallback: false)
    public static let fable = ClaudeModel(id: "claude-fable-5-2", name: "Claude Fable 5.2", input: 8, output: 40, cacheRead: 0.20, supportsFallback: false)

    public static let all: [ClaudeModel] = [.opus, .sonnet, .haiku, .fable]
    public static let defaultModel = ClaudeModel.opus

    public static func with(id: String) -> ClaudeModel {
        all.first { $0.id == id } ?? defaultModel
    }

    /// Rough cost of preparing `words` source words at one level (see docs/API_COST.md).
    public func estimatedBookCost(words: Int) -> Double {
        let inputTokens = Double(words) * 3.4 + Double(words / ChunkPlanner.defaultWordsPerChunk + 1) * 2_000
        let outputTokens = Double(words) * 21
        return (inputTokens * input + outputTokens * output) / 1_000_000
    }
}

public struct Completion: Sendable {
    public var text: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var stopReason: String?
}

public enum AnthropicError: LocalizedError, Equatable {
    case noAPIKey
    case http(status: Int, message: String)
    case refusal
    case truncated
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .noAPIKey: "No API key"
        case .http(let status, let message): "HTTP \(status): \(message)"
        case .refusal: "The model declined the request"
        case .truncated: "The answer was cut off (max_tokens)"
        case .emptyResponse: "Empty answer"
        }
    }
}

/// Minimal Messages API client over URLSession (there is no official Swift SDK).
/// Used only when the user enters an API key in settings.
public struct AnthropicClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    public var apiKey: String
    public var model: ClaudeModel
    public var session: URLSession

    public init(apiKey: String, model: ClaudeModel, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    /// Builds the request (separate for tests).
    public func makeRequest(system: String?, user: String, maxTokens: Int, effort: String?, cacheSystem: Bool) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model.id,
            "max_tokens": maxTokens,
            "messages": [["role": "user", "content": user]],
        ]
        if let system {
            var block: [String: Any] = ["type": "text", "text": system]
            if cacheSystem { block["cache_control"] = ["type": "ephemeral"] }
            body["system"] = [block]
        }
        if let effort { body["output_config"] = ["effort": effort] }
        if model.supportsFallback { body["fallbacks"] = "default" }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if model.supportsFallback { request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    public func complete(system: String? = nil, user: String, maxTokens: Int = 16_000,
                         effort: String? = "low", cacheSystem: Bool = false) async throws -> Completion {
        guard !apiKey.isEmpty else { throw AnthropicError.noAPIKey }
        let request = try makeRequest(system: system, user: user, maxTokens: maxTokens, effort: effort, cacheSystem: cacheSystem)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw AnthropicError.http(status: status, message: message)
        }
        return try Self.parse(json)
    }

    static func parse(_ json: [String: Any]) throws -> Completion {
        let stopReason = json["stop_reason"] as? String
        if stopReason == "refusal" { throw AnthropicError.refusal }
        let content = json["content"] as? [[String: Any]] ?? []
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        if stopReason == "max_tokens" { throw AnthropicError.truncated }
        guard !text.isEmpty else { throw AnthropicError.emptyResponse }
        let usage = json["usage"] as? [String: Any] ?? [:]
        return Completion(
            text: text,
            inputTokens: usage["input_tokens"] as? Int ?? 0,
            outputTokens: usage["output_tokens"] as? Int ?? 0,
            cacheReadTokens: usage["cache_read_input_tokens"] as? Int ?? 0,
            cacheWriteTokens: usage["cache_creation_input_tokens"] as? Int ?? 0,
            stopReason: stopReason)
    }
}
