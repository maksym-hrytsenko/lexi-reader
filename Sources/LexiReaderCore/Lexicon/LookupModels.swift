import Foundation

/// Where a translation came from (shown as a small hint in the word card).
public enum LookupSource: String, Codable, Sendable {
    /// Gloss prepared with the book for this very sentence.
    case book
    /// General lexicon entry of the book or of another imported book.
    case lexicon
    /// Built-in core dictionary.
    case core
    /// Apple on-device translation.
    case onDevice
    /// Claude API (live).
    case api
}

/// The instant result of tapping a word.
public struct WordLookup: Codable, Equatable, Sendable {
    public var surface: String
    public var lemma: String
    public var pos: String?
    /// Translation in this sentence, per language ("uk", "ru"); may be partial.
    public var contextual: [String: String]
    /// General translation of the lemma, per language.
    public var general: [String: String]
    public var entry: LexiconEntry?
    public var source: LookupSource

    public init(surface: String, lemma: String, pos: String?, contextual: [String: String],
                general: [String: String] = [:], entry: LexiconEntry? = nil, source: LookupSource) {
        self.surface = surface
        self.lemma = lemma
        self.pos = pos
        self.contextual = contextual
        self.general = general
        self.entry = entry
        self.source = source
    }

    /// The best single translation to show first.
    public func primary(_ language: TranslationLanguage) -> String? {
        contextual[language.rawValue]?.nonEmpty ?? general[language.rawValue]?.nonEmpty
    }
}

/// "More" card content: produced by the API, or composed from the lexicon offline.
public struct WordDetails: Codable, Equatable, Sendable {
    public struct Pair: Codable, Equatable, Sendable {
        public var uk: String
        public var ru: String

        public init(uk: String, ru: String) {
            self.uk = uk
            self.ru = ru
        }

        public func value(_ language: TranslationLanguage) -> String { language == .uk ? uk : ru }
    }

    public var lemma: String
    public var pos: String?
    public var context: Pair?
    public var sentence: Pair?
    public var explanation: Pair?
    public var general: Pair?
    public var senses: [Sense]?
    public var forms: [String]?
    public var examples: [String]?
    public var level: String?

    public init(lemma: String, pos: String?, context: Pair? = nil, sentence: Pair? = nil, explanation: Pair? = nil,
                general: Pair? = nil, senses: [Sense]? = nil, forms: [String]? = nil, examples: [String]? = nil, level: String? = nil) {
        self.lemma = lemma
        self.pos = pos
        self.context = context
        self.sentence = sentence
        self.explanation = explanation
        self.general = general
        self.senses = senses
        self.forms = forms
        self.examples = examples
        self.level = level
    }

    public init(entry: LexiconEntry, context: Pair?, sentence: Pair?) {
        self.init(lemma: entry.lemma, pos: entry.pos, context: context, sentence: sentence,
                  explanation: entry.note.flatMap { note in note["uk"].map { Pair(uk: $0, ru: note["ru"] ?? $0) } },
                  general: Pair(uk: entry.uk, ru: entry.ru), senses: entry.senses, forms: entry.forms,
                  examples: entry.examples, level: entry.level)
    }

    public static func parse(_ reply: String) throws -> WordDetails {
        try JSONDecoder().decode(WordDetails.self, from: Data(JSONExtractor.object(in: reply).utf8))
    }

    /// A lexicon entry to remember for offline lookups.
    public var lexiconEntry: LexiconEntry? {
        guard let general, let pos, !general.uk.isEmpty else { return nil }
        return LexiconEntry(lemma: lemma, pos: pos, uk: general.uk, ru: general.ru, senses: senses,
                            forms: forms, examples: examples, level: level)
    }
}
