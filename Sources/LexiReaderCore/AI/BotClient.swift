import Foundation

/// A word sent from the reader to the English bot (docs/BOT_INTEGRATION.md).
public struct BotWord: Codable, Equatable, Sendable {
    /// Dictionary form (what the bot stores and checks duplicates by).
    public var english: String
    /// Contextual translation per language: {"uk": ..., "ru": ...}.
    public var translations: [String: String]
    /// The sentence from the book where the word was met.
    public var sentence: String
    public var sentenceTranslations: [String: String]?
    public var book: String
    public var level: String?

    public init(english: String, translations: [String: String], sentence: String,
                sentenceTranslations: [String: String]? = nil, book: String, level: String? = nil) {
        self.english = english
        self.translations = translations
        self.sentence = sentence
        self.sentenceTranslations = sentenceTranslations
        self.book = book
        self.level = level
    }

    enum CodingKeys: String, CodingKey {
        case english, translations, sentence, book, level
        case sentenceTranslations = "sentence_translations"
    }
}

public struct BotReply: Codable, Equatable, Sendable {
    /// "added" — a new word in the user's learning; "exists" — already there, only the encounter was recorded.
    public var status: String
    public var english: String
    public var translation: String?
    public var learned: Bool?
}

public enum BotError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case http(Int, String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "The bot is not connected"
        case .unauthorized: "The bot rejected the key"
        case .http(let code, let message): "HTTP \(code): \(message)"
        case .badResponse: "Unexpected answer from the bot"
        }
    }
}

/// HTTPS client of the bot's reader endpoint: `POST <base>/reader/words`, `GET <base>/reader/ping`,
/// authorised with the personal key the bot issues with /reader (bound to the Telegram id).
public struct BotClient: Sendable {
    public var baseURL: URL
    public var token: String
    public var session: URLSession

    public init?(baseURL: String, token: String, session: URLSession = .shared) {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !token.isEmpty, let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http" else { return nil }
        self.baseURL = url
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func makeAddRequest(_ word: BotWord) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("reader/words"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(word)
        return request
    }

    public func add(_ word: BotWord) async throws -> BotReply {
        try await send(makeAddRequest(word))
    }

    /// Checks the connection; returns the bot's greeting (user name).
    public func ping() async throws -> String {
        var request = URLRequest(url: baseURL.appendingPathComponent("reader/ping"))
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try check(response, data)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard json?["ok"] as? Bool == true else { throw BotError.badResponse }
        return json?["user"] as? String ?? ""
    }

    private func send(_ request: URLRequest) async throws -> BotReply {
        let (data, response) = try await session.data(for: request)
        try check(response, data)
        guard let reply = try? JSONDecoder().decode(BotReply.self, from: data) else { throw BotError.badResponse }
        return reply
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw BotError.unauthorized }
        guard (200..<300).contains(status) else {
            let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            throw BotError.http(status, message ?? "")
        }
    }
}
