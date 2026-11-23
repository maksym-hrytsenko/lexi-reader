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
    /// 401: the key is unknown (revoked or replaced by a new /reader).
    case unauthorized
    /// 403: the key belongs to another Telegram user, or this user may not use the reader.
    case forbidden(String)
    case http(Int, String)
    case badResponse
    /// The bot answered for another Telegram user than the one in the settings.
    case wrongUser(Int64)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "The bot is not connected"
        case .unauthorized: "The bot rejected the key"
        case .forbidden(let message): "The bot refused: \(message)"
        case .http(let code, let message): "HTTP \(code): \(message)"
        case .badResponse: "Unexpected answer from the bot"
        case .wrongUser(let id): "The key belongs to Telegram user \(id)"
        }
    }

    /// Whether a word that failed with this error should wait in the outbox and be sent later:
    /// no connection, a timeout, or the server (or its proxy) being down. Rejections are final.
    public static func isRetryable(_ error: Error) -> Bool {
        if let error = error as? BotError {
            if case .http(let code, _) = error { return code >= 500 || code == 408 || code == 429 }
            return false
        }
        if let error = error as? URLError {
            let retryable: Set<URLError.Code> = [
                .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
                .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive, .secureConnectionFailed,
                .cannotLoadFromNetwork, .backgroundSessionWasDisconnected,
            ]
            return retryable.contains(error.code)
        }
        return false
    }
}

/// HTTPS client of the bot's reader endpoint: `POST <base>/reader/words`, `GET <base>/reader/ping`.
/// Every request carries the personal key the bot issues with /reader and the Telegram id of its
/// owner (`X-Telegram-User-Id`): the bot accepts the key only together with that id, and adds
/// words only to that user's profile.
public struct BotClient: Sendable {
    public static let telegramIDHeader = "X-Telegram-User-Id"

    public var baseURL: URL
    public var token: String
    public var telegramID: Int64
    public var session: URLSession

    public init?(baseURL: String, token: String, telegramID: String, session: URLSession = .shared) {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let id = Self.parseTelegramID(telegramID),
              let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http", url.host() != nil else { return nil }
        self.baseURL = url
        self.token = token
        self.telegramID = id
        self.session = session
    }

    /// A Telegram user id: digits only (spaces ignored), positive.
    public static func parseTelegramID(_ text: String) -> Int64? {
        let digits = text.filter { !$0.isWhitespace }
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), let id = Int64(digits), id > 0 else { return nil }
        return id
    }

    private func authorize(_ request: inout URLRequest) {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(String(telegramID), forHTTPHeaderField: Self.telegramIDHeader)
    }

    public func makeAddRequest(_ word: BotWord) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("reader/words"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(word)
        return request
    }

    public func add(_ word: BotWord) async throws -> BotReply {
        try await send(makeAddRequest(word))
    }

    public func makePingRequest() -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("reader/ping"))
        request.timeoutInterval = 15
        authorize(&request)
        return request
    }

    /// Checks the connection; returns the name of the bot user the key belongs to.
    public func ping() async throws -> String {
        let (data, response) = try await session.data(for: makePingRequest())
        try Self.check(response, data)
        return try parsePing(data)
    }

    public func parsePing(_ data: Data) throws -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard json?["ok"] as? Bool == true else { throw BotError.badResponse }
        if let id = (json?["telegram_id"] as? NSNumber)?.int64Value, id != telegramID { throw BotError.wrongUser(id) }
        return json?["user"] as? String ?? ""
    }

    private func send(_ request: URLRequest) async throws -> BotReply {
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data)
        guard let reply = try? JSONDecoder().decode(BotReply.self, from: data) else { throw BotError.badResponse }
        return reply
    }

    public static func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? ""
        if status == 401 { throw BotError.unauthorized }
        if status == 403 { throw BotError.forbidden(message) }
        guard (200..<300).contains(status) else { throw BotError.http(status, message) }
    }
}
