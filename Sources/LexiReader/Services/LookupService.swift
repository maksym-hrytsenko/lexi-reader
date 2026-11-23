import Foundation
import LexiReaderCore
import LexiReaderStorage

/// Finds translations for a tapped word, cheapest source first:
/// 1. the gloss prepared with the book for this sentence (offline, contextual);
/// 2. the book's lexicon and the user's lexicon from all imported books (offline, general);
/// 3. the built-in core dictionary (offline, general);
/// 4. cached answers of earlier live lookups;
/// 5. live: the Claude API when a key is set and live mode is on, otherwise Apple's
///    on-device translator. Every live answer is cached so it is never paid for twice.
@MainActor
final class LookupService {
    private let lexicon: LexiconStore
    private let core: CoreLexicon
    private let translator: OnDeviceTranslator
    private let settings: SettingsModel
    private var bookIndex: (id: String, byLemma: [String: [LexiconEntry]])?

    init(lexicon: LexiconStore, core: CoreLexicon = .shared, translator: OnDeviceTranslator, settings: SettingsModel) {
        self.lexicon = lexicon
        self.core = core
        self.translator = translator
        self.settings = settings
    }

    var canUseAPI: Bool { settings.liveAPI && settings.apiClient != nil }

    // MARK: - Instant (offline) lookup

    /// Everything available without network, in one call (used to show the card instantly).
    func instant(word: LocatedWord, sentence: Sentence, book: LexiBook) -> WordLookup {
        let analysis = Lemmatizer.analyze(sentence: sentence.en, range: word.range)
        let matches = GlossMatcher.match(sentence.glosses, in: sentence.en)
        if let match = GlossMatcher.gloss(at: word.range.location, in: matches) {
            let gloss = match.gloss
            let parts = gloss.key.split(separator: "|", maxSplits: 1).map(String.init)
            let entry = gloss.key.isEmpty ? nil : (book.lexicon[gloss.key] ?? lexicon.entry(key: gloss.key))
            return WordLookup(
                surface: gloss.surface,
                lemma: parts.first ?? analysis.lemma,
                pos: parts.count > 1 ? parts[1] : (gloss.key.isEmpty ? "name" : analysis.pos),
                contextual: ["uk": gloss.uk, "ru": gloss.ru],
                general: entry.map { ["uk": $0.uk, "ru": $0.ru] } ?? [:],
                entry: entry,
                source: .book)
        }
        if let entry = bookEntries(book, lemma: analysis.lemma, pos: analysis.pos).first
            ?? lexicon.entries(lemma: analysis.lemma, pos: analysis.pos).first
            ?? lexicon.entries(lemma: word.text.lowercased(), pos: analysis.pos).first {
            var lookup = WordLookup(surface: word.text, lemma: entry.lemma, pos: entry.pos,
                                    contextual: [:], general: ["uk": entry.uk, "ru": entry.ru], entry: entry, source: .lexicon)
            if let cached = cachedContextual(word: word.text, sentence: sentence.en) { lookup.contextual = cached }
            return lookup
        }
        if let entry = core.entry(surface: word.text, lemma: analysis.lemma) {
            var lookup = WordLookup(surface: word.text, lemma: entry.isFunctionWord ? word.text.lowercased() : analysis.lemma,
                                    pos: analysis.pos, contextual: [:], general: ["uk": entry.uk, "ru": entry.ru], source: .core)
            if let cached = cachedContextual(word: word.text, sentence: sentence.en) { lookup.contextual = cached }
            return lookup
        }
        var lookup = WordLookup(surface: word.text, lemma: analysis.lemma, pos: analysis.pos, contextual: [:], source: .onDevice)
        if let cached = cachedContextual(word: word.text, sentence: sentence.en) {
            lookup.contextual = cached
            lookup.source = cached["source"] == LookupSource.api.rawValue ? .api : .onDevice
            lookup.contextual["source"] = nil
        }
        return lookup
    }

    private func bookEntries(_ book: LexiBook, lemma: String, pos: String?) -> [LexiconEntry] {
        if bookIndex?.id != book.id {
            bookIndex = (book.id, Dictionary(grouping: book.lexicon.values) { $0.lemma.lowercased() })
        }
        let entries = bookIndex?.byLemma[lemma.lowercased()] ?? []
        guard let pos else { return entries }
        return entries.sorted { ($0.pos == pos ? 0 : 1) < ($1.pos == pos ? 0 : 1) }
    }

    // MARK: - Live contextual translation

    private func contextualKey(_ word: String, _ sentence: String) -> String {
        LexiconStore.key("ctx", word, StableHash.hex(sentence))
    }

    private func cachedContextual(word: String, sentence: String) -> [String: String]? {
        lexicon.cached([String: String].self, key: contextualKey(word, sentence))
    }

    /// Fills in the contextual translation when the instant lookup has none.
    func refine(_ lookup: WordLookup, sentence: Sentence) async -> WordLookup {
        let language = settings.translationLanguage
        guard lookup.contextual[language.rawValue]?.isEmpty ?? true else { return lookup }
        var result = lookup
        if canUseAPI, let client = settings.apiClient {
            do {
                let completion = try await client.complete(user: PromptLibrary.wordQuick(word: lookup.surface, sentence: sentence.en),
                                                           maxTokens: 2_000, effort: "low")
                let object = try JSONSerialization.jsonObject(with: Data(JSONExtractor.object(in: completion.text).utf8)) as? [String: Any] ?? [:]
                var contextual: [String: String] = [:]
                for code in ["uk", "ru"] { if let value = object[code] as? String, !value.isEmpty { contextual[code] = value } }
                if !contextual.isEmpty {
                    result.contextual = contextual
                    if let lemma = object["lemma"] as? String, !lemma.isEmpty, lookup.source != .book { result.lemma = lemma }
                    if let pos = object["pos"] as? String, !pos.isEmpty, result.pos == nil { result.pos = pos }
                    if result.source != .lexicon && result.source != .core { result.source = .api }
                    var cached = contextual
                    cached["source"] = LookupSource.api.rawValue
                    lexicon.cache(cached, key: contextualKey(lookup.surface, sentence.en))
                    return result
                }
            } catch {
                // fall through to the on-device translator
            }
        }
        if let text = try? await translator.translate(lookup.surface, to: language) {
            var cached = cachedContextual(word: lookup.surface, sentence: sentence.en) ?? [:]
            cached[language.rawValue] = text
            cached["source"] = LookupSource.onDevice.rawValue
            lexicon.cache(cached, key: contextualKey(lookup.surface, sentence.en))
            result.contextual[language.rawValue] = text
        }
        return result
    }

    // MARK: - Sentence translation

    func sentenceTranslation(_ sentence: Sentence) async -> String? {
        let language = settings.translationLanguage
        if let prepared = sentence.translation(language), !prepared.isEmpty { return prepared }
        let key = LexiconStore.key("sentence", StableHash.hex(sentence.en))
        var cached = lexicon.cached([String: String].self, key: key) ?? [:]
        if let value = cached[language.rawValue] { return value }
        if canUseAPI, let client = settings.apiClient,
           let completion = try? await client.complete(user: PromptLibrary.sentence(sentence.en), maxTokens: 2_000, effort: "low"),
           let object = try? JSONSerialization.jsonObject(with: Data(JSONExtractor.object(in: completion.text).utf8)) as? [String: String] {
            cached.merge(object) { _, new in new }
            lexicon.cache(cached, key: key)
            if let value = object[language.rawValue] { return value }
        }
        if let text = try? await translator.translate(sentence.en, to: language) {
            cached[language.rawValue] = text
            lexicon.cache(cached, key: key)
            return text
        }
        return nil
    }

    /// A paragraph's translation: the prepared one, otherwise its sentences one by one
    /// (each goes through the same cache as a single sentence, so nothing is paid twice).
    func paragraphTranslation(_ paragraph: Paragraph) async -> String? {
        if let prepared = paragraph.translation(settings.translationLanguage), !prepared.isEmpty { return prepared }
        var parts: [String] = []
        for sentence in paragraph.sentences {
            guard let text = await sentenceTranslation(sentence) else { return nil }
            parts.append(text)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: - "More"

    /// Offline details when a lexicon entry is known; otherwise nil (the card offers the API).
    func offlineDetails(for lookup: WordLookup, sentence: Sentence) -> WordDetails? {
        guard let entry = lookup.entry else { return nil }
        let context = lookup.contextual["uk"].map { WordDetails.Pair(uk: $0, ru: lookup.contextual["ru"] ?? $0) }
        let sentencePair = sentence.uk.map { WordDetails.Pair(uk: $0, ru: sentence.ru ?? $0) }
        return WordDetails(entry: entry, context: context, sentence: sentencePair)
    }

    /// Full explanation from the API (cached; the general entry is added to the user's lexicon).
    func apiDetails(for lookup: WordLookup, sentence: Sentence) async throws -> WordDetails {
        let key = LexiconStore.key("details", lookup.surface, StableHash.hex(sentence.en))
        if let cached = lexicon.cached(WordDetails.self, key: key) { return cached }
        guard let client = settings.apiClient else { throw AnthropicError.noAPIKey }
        let completion = try await client.complete(user: PromptLibrary.wordDetails(word: lookup.surface, sentence: sentence.en),
                                                   maxTokens: 4_000, effort: "low")
        let details = try WordDetails.parse(completion.text)
        lexicon.cache(details, key: key)
        if let entry = details.lexiconEntry { try? lexicon.add([entry], source: "api") }
        return details
    }
}
