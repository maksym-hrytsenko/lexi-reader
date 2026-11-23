import Foundation
import LexiReaderCore

/// A word the user saved while reading.
public struct VocabularyEntry: Codable, Hashable, Identifiable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable { case new, learning, learned }
    /// `queued`: waiting in the outbox (no connection); `added`/`exists`: the bot's answer.
    public enum BotStatus: String, Codable, Sendable { case added, exists, queued }

    public var id: UUID
    /// Form in the text ("gave").
    public var surface: String
    /// Dictionary form ("give up").
    public var lemma: String
    public var pos: String?
    /// Contextual translation per language.
    public var translations: [String: String]
    /// General translation per language.
    public var general: [String: String]?
    public var sentence: String
    public var sentenceTranslations: [String: String]?
    public var bookID: String
    public var bookTitle: String
    public var level: String?
    public var addedAt: Date
    public var status: Status
    public var botStatus: BotStatus?
    public var botSentAt: Date?

    public init(surface: String, lemma: String, pos: String?, translations: [String: String], general: [String: String]?,
                sentence: String, sentenceTranslations: [String: String]?, bookID: String, bookTitle: String,
                level: String?, addedAt: Date = Date()) {
        id = UUID()
        self.surface = surface
        self.lemma = lemma
        self.pos = pos
        self.translations = translations
        self.general = general
        self.sentence = sentence
        self.sentenceTranslations = sentenceTranslations
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.level = level
        self.addedAt = addedAt
        status = .new
    }

    public func translation(_ language: TranslationLanguage) -> String {
        translations[language.rawValue] ?? general?[language.rawValue] ?? ""
    }
}

/// `vocabulary.json`: the saved words, newest first.
public final class VocabularyStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(directory: URL) {
        url = directory.appendingPathComponent("vocabulary.json")
    }

    public func all() -> [VocabularyEntry] {
        (JSONFile.read([VocabularyEntry].self, from: url) ?? []).sorted { $0.addedAt > $1.addedAt }
    }

    /// Saves a word; the same lemma from the same book is updated instead of duplicated.
    @discardableResult
    public func save(_ entry: VocabularyEntry) -> VocabularyEntry {
        lock.lock(); defer { lock.unlock() }
        var entries = all()
        var saved = entry
        if let index = entries.firstIndex(where: { $0.lemma.lowercased() == entry.lemma.lowercased() && $0.bookID == entry.bookID }) {
            saved.id = entries[index].id
            saved.status = entries[index].status
            saved.botStatus = saved.botStatus ?? entries[index].botStatus
            saved.botSentAt = saved.botSentAt ?? entries[index].botSentAt
            entries[index] = saved
        } else {
            entries.append(saved)
        }
        try? JSONFile.write(entries, to: url)
        return saved
    }

    public func update(_ id: UUID, _ change: (inout VocabularyEntry) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var entries = all()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        try? JSONFile.write(entries, to: url)
    }

    public func delete(_ ids: Set<UUID>) {
        lock.lock(); defer { lock.unlock() }
        try? JSONFile.write(all().filter { !ids.contains($0.id) }, to: url)
    }

    /// Lowercase lemmas and surfaces of saved words (to mark them in the text).
    public func knownForms() -> Set<String> {
        Set(all().flatMap { [$0.lemma.lowercased(), $0.surface.lowercased()] })
    }
}

/// Export formats for the saved words.
public enum VocabularyExporter {
    /// CSV with the columns the bot's word table uses (english, translation, example, level) plus extras.
    public static func csv(_ entries: [VocabularyEntry], language: TranslationLanguage) -> String {
        func field(_ value: String?) -> String {
            let text = value ?? ""
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = ["english,translation,example,level,translation_uk,translation_ru,book,added_at"]
        let formatter = ISO8601DateFormatter()
        for entry in entries {
            lines.append([
                field(entry.lemma), field(entry.translation(language)), field(entry.sentence), field(entry.level),
                field(entry.translations["uk"]), field(entry.translations["ru"]), field(entry.bookTitle),
                field(formatter.string(from: entry.addedAt)),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// JSON in the bot's import shape (one object per word, same fields as the reader endpoint).
    public static func json(_ entries: [VocabularyEntry]) throws -> Data {
        let words = entries.map {
            BotWord(english: $0.lemma, translations: $0.translations, sentence: $0.sentence,
                    sentenceTranslations: $0.sentenceTranslations, book: $0.bookTitle, level: $0.level)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(WordsFile(words: words))
    }

    private struct WordsFile: Encodable {
        var format = "lexi-words"
        var version = 1
        var words: [BotWord]
    }
}
