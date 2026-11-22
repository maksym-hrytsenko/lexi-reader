import Foundation

/// The single book format of Lexi Reader ("lexi-book", see docs/BOOK_FORMAT.md).
///
/// Every book in the library is stored in this format, whether it was imported from
/// EPUB/FB2/TXT/PDF (English text only) or prepared through the subscription workflow
/// (adapted English + Ukrainian/Russian sentence translations + word glosses + lexicon).
/// One file is one edition (one level) of a work; editions of the same work share `work.id`.
public struct LexiBook: Codable, Hashable, Sendable {
    public static let formatName = "lexi-book"
    public static let currentVersion = 1
    public static let fileExtension = "lexibook"

    public var format: String
    public var version: Int
    public var work: Work
    public var edition: Edition
    public var chapters: [Chapter]
    /// General dictionary entries keyed by `LexiconEntry.key(lemma:pos:)` ("lemma|pos").
    public var lexicon: [String: LexiconEntry]

    public init(work: Work, edition: Edition, chapters: [Chapter], lexicon: [String: LexiconEntry] = [:]) {
        self.format = Self.formatName
        self.version = Self.currentVersion
        self.work = work
        self.edition = edition
        self.chapters = chapters
        self.lexicon = lexicon
    }

    enum CodingKeys: String, CodingKey { case format, version, work, edition, chapters, lexicon }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        work = try c.decode(Work.self, forKey: .work)
        edition = try c.decode(Edition.self, forKey: .edition)
        chapters = try c.decode([Chapter].self, forKey: .chapters)
        lexicon = try c.decodeIfPresent([String: LexiconEntry].self, forKey: .lexicon) ?? [:]
    }

    /// Stable id of this edition in the library: "<work id>.<level>", e.g. "kaidasheva-simya.b1".
    public var id: String { "\(work.id).\(edition.level.lowercased())" }

    public var wordCount: Int { chapters.reduce(0) { $0 + $1.wordCount } }

    /// Whether sentences carry translations into `language`.
    public func hasTranslations(_ language: TranslationLanguage) -> Bool {
        edition.translations.contains(language.rawValue)
    }
}

public struct Work: Codable, Hashable, Sendable {
    /// Slug shared by all editions (levels) of the same book.
    public var id: String
    /// Title per language code ("en", "uk", "ru"); "en" is expected.
    public var title: [String: String]
    public var author: [String: String]?
    /// Language the book was written in ("en", "uk", "ru").
    public var originalLanguage: String

    public init(id: String, title: [String: String], author: [String: String]? = nil, originalLanguage: String) {
        self.id = id
        self.title = title
        self.author = author
        self.originalLanguage = originalLanguage
    }

    public func title(in language: String) -> String {
        title[language] ?? title["en"] ?? title.values.first ?? id
    }

    public func author(in language: String) -> String? {
        guard let author else { return nil }
        return author[language] ?? author["en"] ?? author.values.first
    }
}

public struct Edition: Codable, Hashable, Sendable {
    /// "original" for an unadapted text, otherwise a CEFR level ("A2", "B1", "B2", "C1").
    public var level: String
    /// Language of the reading text; always "en" for now.
    public var language: String
    /// Languages every sentence is translated into ("uk", "ru"); empty for plain imports.
    public var translations: [String]
    /// Whether sentences carry word glosses (prepared books).
    public var glossed: Bool
    public var producedBy: Producer?

    public init(level: String, language: String = "en", translations: [String] = [], glossed: Bool = false, producedBy: Producer? = nil) {
        self.level = level
        self.language = language
        self.translations = translations
        self.glossed = glossed
        self.producedBy = producedBy
    }

    public static let originalLevel = "original"
    public var isOriginal: Bool { level == Self.originalLevel }
    public var cefr: CEFRLevel? { CEFRLevel(rawValue: level) }

    enum CodingKeys: String, CodingKey { case level, language, translations, glossed, producedBy }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decode(String.self, forKey: .level)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        translations = try c.decodeIfPresent([String].self, forKey: .translations) ?? []
        glossed = try c.decodeIfPresent(Bool.self, forKey: .glossed) ?? false
        producedBy = try c.decodeIfPresent(Producer.self, forKey: .producedBy)
    }
}

public struct Producer: Codable, Hashable, Sendable {
    /// "subscription" (chat / Claude Code), "api", "import" (plain file), "manual".
    public var method: String
    public var model: String?
    public var date: String?
    /// Original file name or source description.
    public var source: String?

    public init(method: String, model: String? = nil, date: String? = nil, source: String? = nil) {
        self.method = method
        self.model = model
        self.date = date
        self.source = source
    }
}

public struct Chapter: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: [String: String]
    public var paragraphs: [Paragraph]

    public init(id: String, title: [String: String], paragraphs: [Paragraph]) {
        self.id = id
        self.title = title
        self.paragraphs = paragraphs
    }

    public func title(in language: String) -> String {
        title[language] ?? title["en"] ?? title.values.first ?? id
    }

    public var wordCount: Int { paragraphs.reduce(0) { $0 + $1.wordCount } }
}

public struct Paragraph: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case text, heading, quote }

    public var id: String
    public var kind: Kind
    public var sentences: [Sentence]

    public init(id: String, kind: Kind = .text, sentences: [Sentence]) {
        self.id = id
        self.kind = kind
        self.sentences = sentences
    }

    enum CodingKeys: String, CodingKey { case id, kind, sentences }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .text
        sentences = try c.decode([Sentence].self, forKey: .sentences)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        if kind != .text { try c.encode(kind, forKey: .kind) }
        try c.encode(sentences, forKey: .sentences)
    }

    /// English text of the paragraph (sentences joined by a space).
    public var text: String { sentences.map(\.en).joined(separator: " ") }

    public func translation(_ language: TranslationLanguage) -> String? {
        let parts = sentences.compactMap { $0.translation(language) }
        return parts.count == sentences.count && !parts.isEmpty ? parts.joined(separator: " ") : nil
    }

    public var wordCount: Int { sentences.reduce(0) { $0 + WordCounter.count($1.en) } }
}

/// One English sentence aligned with its translations and word glosses.
public struct Sentence: Codable, Hashable, Sendable {
    public var en: String
    public var uk: String?
    public var ru: String?
    /// Contextual translations of the words of this sentence, in reading order.
    public var g: [Gloss]?

    public init(en: String, uk: String? = nil, ru: String? = nil, g: [Gloss]? = nil) {
        self.en = en
        self.uk = uk
        self.ru = ru
        self.g = g
    }

    public func translation(_ language: TranslationLanguage) -> String? {
        switch language {
        case .uk: uk
        case .ru: ru
        }
    }

    public var glosses: [Gloss] { g ?? [] }
}

/// A word (or phrase) of a sentence with its translation in this context.
/// Encoded compactly as `["surface", "lemma|pos", "uk", "ru"]`; the key is empty
/// for names and words without a lexicon entry.
public struct Gloss: Codable, Hashable, Sendable {
    public var surface: String
    public var key: String
    public var uk: String
    public var ru: String

    public init(surface: String, key: String, uk: String, ru: String) {
        self.surface = surface
        self.key = key
        self.uk = uk
        self.ru = ru
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        surface = try c.decode(String.self)
        key = try c.decodeIfPresent(String.self) ?? ""
        uk = try c.decodeIfPresent(String.self) ?? ""
        ru = try c.decodeIfPresent(String.self) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(surface)
        try c.encode(key)
        try c.encode(uk)
        try c.encode(ru)
    }

    public func translation(_ language: TranslationLanguage) -> String {
        language == .uk ? uk : ru
    }
}

/// General dictionary entry of a lemma (all its meanings, not only the one in a sentence).
public struct LexiconEntry: Codable, Hashable, Sendable {
    public var lemma: String
    public var pos: String
    /// Short general translation ("книга; книжка").
    public var uk: String
    public var ru: String
    /// Main meanings: English definition with translations.
    public var senses: [Sense]?
    /// Inflected forms ("gave", "given", "gives").
    public var forms: [String]?
    /// Short English examples.
    public var examples: [String]?
    /// CEFR level of the word, if known.
    public var level: String?
    /// Usage note per language.
    public var note: [String: String]?

    public init(lemma: String, pos: String, uk: String, ru: String, senses: [Sense]? = nil,
                forms: [String]? = nil, examples: [String]? = nil, level: String? = nil, note: [String: String]? = nil) {
        self.lemma = lemma
        self.pos = pos
        self.uk = uk
        self.ru = ru
        self.senses = senses
        self.forms = forms
        self.examples = examples
        self.level = level
        self.note = note
    }

    public static func key(lemma: String, pos: String) -> String {
        "\(lemma.lowercased())|\(pos.lowercased())"
    }

    public var key: String { Self.key(lemma: lemma, pos: pos) }

    public func translation(_ language: TranslationLanguage) -> String {
        language == .uk ? uk : ru
    }
}

public struct Sense: Codable, Hashable, Sendable {
    public var en: String
    public var uk: String
    public var ru: String

    public init(en: String, uk: String, ru: String) {
        self.en = en
        self.uk = uk
        self.ru = ru
    }

    public func translation(_ language: TranslationLanguage) -> String {
        language == .uk ? uk : ru
    }
}

public enum CEFRLevel: String, Codable, CaseIterable, Sendable, Comparable {
    case a1 = "A1", a2 = "A2", b1 = "B1", b2 = "B2", c1 = "C1", c2 = "C2"

    public static func < (lhs: CEFRLevel, rhs: CEFRLevel) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// Levels a book can be adapted to.
    public static let adaptable: [CEFRLevel] = [.a2, .b1, .b2, .c1]
}

/// Language the user reads translations in.
public enum TranslationLanguage: String, Codable, CaseIterable, Sendable {
    case uk, ru
}
