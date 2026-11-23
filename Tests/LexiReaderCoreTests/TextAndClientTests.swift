import Foundation
import Testing
@testable import LexiReaderCore

@Suite struct TextTests {
    @Test func wordAtOffset() {
        let text = "She didn't look—at the well-known door."
        #expect(WordLocator.word(in: text, at: 6)?.text == "didn't")
        #expect(WordLocator.word(in: text, at: 25)?.text == "well-known")
        #expect(WordLocator.word(in: text, at: 3)?.text == "She") // just after a word
        #expect(WordLocator.word(in: text, at: 15)?.text == "look") // the dash right after "look"
        #expect(WordLocator.words(in: "A b, c.").map(\.text) == ["A", "b", "c"])
    }

    @Test func lemmas() {
        #expect(Lemmatizer.fallbackLemma("went") == "go")
        #expect(Lemmatizer.fallbackLemma("stories") == "story")
        #expect(Lemmatizer.fallbackLemma("stopped") == "stop")
        #expect(Lemmatizer.fallbackLemma("running") == "run")
        #expect(Lemmatizer.fallbackLemma("boxes") == "box")
        #expect(Lemmatizer.fallbackLemma("glass") == "glass")
        let sentence = "The children were running home."
        let analysis = Lemmatizer.analyze(sentence: sentence, range: NSRange(location: 4, length: 8))
        #expect(analysis.lemma == "child")
        #expect(analysis.pos == "noun")
    }

    @Test func glossMatchingFollowsReadingOrder() {
        let sentence = "The lighthouse light: the light was bright."
        let glosses = [
            Gloss(surface: "lighthouse", key: "lighthouse|noun", uk: "маяка", ru: "маяка"),
            Gloss(surface: "light", key: "light|noun", uk: "світло", ru: "свет"),
            Gloss(surface: "light", key: "light|noun", uk: "світло2", ru: "свет2"),
        ]
        let matches = GlossMatcher.match(glosses, in: sentence)
        #expect(matches.map(\.range.location) == [4, 15, 26])
        #expect(GlossMatcher.gloss(at: 27, in: matches)?.gloss.uk == "світло2")
    }

    @Test func phraseGlossWinsOverItsWords() {
        let matches = GlossMatcher.match([Gloss(surface: "turned on", key: "turn on|phrasal verb", uk: "увімкнув", ru: "включил")],
                                         in: "He turned on the light.")
        #expect(GlossMatcher.gloss(at: 4, in: matches)?.gloss.key == "turn on|phrasal verb")
        #expect(GlossMatcher.gloss(at: 11, in: matches)?.gloss.key == "turn on|phrasal verb")
    }

    @Test func slugsAndHashes() {
        let ukrainian = Slug.make("Кайдашева сім'я")
        #expect(ukrainian.hasPrefix("ka") && ukrainian.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        #expect(Slug.make("The Hare & the Tortoise!") == "the-hare-the-tortoise")
        #expect(StableHash.hex("abc") == StableHash.hex("abc"))
        #expect(StableHash.hex("abc") != StableHash.hex("abd"))
    }

    @Test func coreLexiconIsBundled() {
        let core = CoreLexicon.shared
        #expect(core.count > 5000)
        #expect(core.entry(surface: "the", lemma: nil)?.isFunctionWord == true)
        #expect(core.entry(surface: "Schedules", lemma: "schedule")?.uk.isEmpty == false)
    }
}

@Suite struct ClientTests {
    @Test func anthropicRequestShape() throws {
        let client = AnthropicClient(apiKey: "test-key", model: .opus)
        let request = try client.makeRequest(system: "sys", user: "hello", maxTokens: 100, effort: "low", cacheSystem: true)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["fallbacks"] as? String == "default")
        #expect((body["output_config"] as? [String: String])?["effort"] == "low")
        #expect(body["temperature"] == nil)
        let system = (body["system"] as? [[String: Any]])?.first
        #expect((system?["cache_control"] as? [String: String])?["type"] == "ephemeral")

        let haiku = try AnthropicClient(apiKey: "k", model: .haiku).makeRequest(system: nil, user: "x", maxTokens: 10, effort: nil, cacheSystem: false)
        #expect(haiku.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test func anthropicResponseParsing() throws {
        let completion = try AnthropicClient.parse([
            "stop_reason": "end_turn",
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": "{\"uk\":\"так\"}"]],
            "usage": ["input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 3],
        ])
        #expect(completion.text == "{\"uk\":\"так\"}")
        #expect(completion.cacheReadTokens == 3)
        #expect(throws: AnthropicError.refusal) { try AnthropicClient.parse(["stop_reason": "refusal", "content": []]) }
    }

    @Test func botRequestShape() throws {
        let client = try #require(BotClient(baseURL: "https://bot.example.com/ ", token: " secret ", telegramID: " 123456789 "))
        let word = BotWord(english: "give up", translations: ["uk": "здався"], sentence: "He gave up.", book: "Test", level: "B1")
        let request = try client.makeAddRequest(word)
        #expect(request.url?.absoluteString == "https://bot.example.com/reader/words")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "X-Telegram-User-Id") == "123456789")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["english"] as? String == "give up")
        #expect(body["sentence"] as? String == "He gave up.")
        #expect(body["telegram_id"] == nil)
        let ping = client.makePingRequest()
        #expect(ping.url?.absoluteString == "https://bot.example.com/reader/ping")
        #expect(ping.value(forHTTPHeaderField: "X-Telegram-User-Id") == "123456789")
        #expect(BotClient(baseURL: "", token: "x", telegramID: "1") == nil)
        #expect(BotClient(baseURL: "https://x", token: "", telegramID: "1") == nil)
        #expect(BotClient(baseURL: "https://x", token: "x", telegramID: "") == nil)
        #expect(BotClient(baseURL: "https://x", token: "x", telegramID: "@me") == nil)
        #expect(BotClient.parseTelegramID("-5") == nil)
    }

    @Test func botPingAndErrors() throws {
        let client = try #require(BotClient(baseURL: "https://bot.example.com", token: "k", telegramID: "42"))
        #expect(try client.parsePing(Data(#"{"ok": true, "user": "Max", "telegram_id": 42}"#.utf8)) == "Max")
        #expect(throws: BotError.wrongUser(7)) { try client.parsePing(Data(#"{"ok": true, "user": "X", "telegram_id": 7}"#.utf8)) }
        #expect(throws: BotError.badResponse) { try client.parsePing(Data("{}".utf8)) }

        func response(_ code: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: client.baseURL, statusCode: code, httpVersion: nil, headerFields: nil)!
        }
        let body = Data(#"{"error": "the key belongs to another Telegram user"}"#.utf8)
        #expect(throws: BotError.unauthorized) { try BotClient.check(response(401), body) }
        #expect(throws: BotError.forbidden("the key belongs to another Telegram user")) { try BotClient.check(response(403), body) }
        #expect(throws: BotError.http(502, "")) { try BotClient.check(response(502), Data()) }
        try BotClient.check(response(200), Data())

        // Connection problems and a down server wait in the outbox; rejections are final.
        #expect(BotError.isRetryable(URLError(.notConnectedToInternet)))
        #expect(BotError.isRetryable(URLError(.timedOut)))
        #expect(BotError.isRetryable(URLError(.cannotConnectToHost)))
        #expect(BotError.isRetryable(BotError.http(502, "")))
        #expect(!BotError.isRetryable(BotError.http(400, "bad")))
        #expect(!BotError.isRetryable(BotError.unauthorized))
        #expect(!BotError.isRetryable(BotError.forbidden("")))
        #expect(!BotError.isRetryable(URLError(.badURL)))
    }

    @Test func wordDetailsParsing() throws {
        let details = try WordDetails.parse("""
        Here: {"lemma":"save","pos":"verb","context":{"uk":"врятували","ru":"спасли"},"general":{"uk":"рятувати","ru":"спасать"},"senses":[{"en":"to rescue","uk":"рятувати","ru":"спасать"}],"examples":["Save me."],"level":"A2"}
        """)
        #expect(details.context?.value(.uk) == "врятували")
        #expect(details.lexiconEntry?.key == "save|verb")
    }
}
