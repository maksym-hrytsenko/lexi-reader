import Foundation

public enum LexiBookCodec {
    public static func decode(_ data: Data) throws -> LexiBook {
        do {
            return try JSONDecoder().decode(LexiBook.self, from: data)
        } catch let error as DecodingError {
            throw BookImportError.invalidLexiBook([describe(error)])
        }
    }

    public static func encode(_ book: LexiBook, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(book)
    }

    static func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        }
        switch error {
        case .keyNotFound(let key, let context): return "missing '\(key.stringValue)' at \(path(context))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return "\(context.debugDescription) at \(path(context))"
        @unknown default: return "\(error)"
        }
    }
}

/// Structural and content checks for a lexi-book (the same rules as `tools/lexi.py validate`).
public enum LexiBookValidator {
    public struct Report: Sendable {
        public var errors: [String] = []
        public var warnings: [String] = []
        /// Share of content words in glossed books that have a gloss (0...1).
        public var glossCoverage: Double?
        public var isValid: Bool { errors.isEmpty }
    }

    /// Words the app translates itself (built-in function word list), so they need no gloss.
    public static let functionWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "of", "to", "in", "on", "at", "by", "for", "with", "from",
        "as", "is", "are", "was", "were", "be", "been", "am", "i", "you", "he", "she", "it", "we", "they", "me",
        "him", "her", "us", "them", "my", "your", "his", "its", "our", "their", "this", "that", "these", "those",
        "not", "no", "do", "does", "did", "have", "has", "had", "will", "would", "can", "could", "so", "than",
        "then", "there", "here", "what", "who", "which", "when", "where", "how", "all", "s", "t", "d", "ll", "m", "re", "ve",
    ]

    /// The list shown to the model (without contraction fragments like "s" or "ll").
    public static var promptFunctionWords: [String] {
        functionWords.subtracting(["s", "t", "d", "ll", "m", "re", "ve"]).sorted()
    }

    public static func validate(_ book: LexiBook) -> Report {
        var report = Report()
        if book.format != LexiBook.formatName { report.errors.append("format must be '\(LexiBook.formatName)'") }
        if book.version > LexiBook.currentVersion { report.errors.append("version \(book.version) is newer than supported \(LexiBook.currentVersion)") }
        if book.work.id.isEmpty || book.work.id != Slug.make(book.work.id) { report.errors.append("work.id must be a lowercase slug") }
        if book.work.title["en"]?.isEmpty ?? true { report.errors.append("work.title.en is required") }
        let level = book.edition.level
        if level != Edition.originalLevel && CEFRLevel(rawValue: level) == nil {
            report.errors.append("edition.level must be 'original' or A1…C2, got '\(level)'")
        }
        if book.edition.language != "en" { report.errors.append("edition.language must be 'en'") }
        for code in book.edition.translations where TranslationLanguage(rawValue: code) == nil {
            report.errors.append("unknown translation language '\(code)'")
        }
        if book.chapters.isEmpty { report.errors.append("no chapters") }

        var seenParagraphs = Set<String>()
        var seenChapters = Set<String>()
        var contentWords = 0
        var glossedWords = 0
        for chapter in book.chapters {
            if !seenChapters.insert(chapter.id).inserted { report.errors.append("duplicate chapter id \(chapter.id)") }
            if chapter.paragraphs.isEmpty { report.warnings.append("chapter \(chapter.id) is empty") }
            for code in book.edition.translations where chapter.title[code]?.isEmpty ?? true {
                report.warnings.append("chapter \(chapter.id) has no title in '\(code)'")
            }
            for paragraph in chapter.paragraphs {
                if !seenParagraphs.insert(paragraph.id).inserted { report.errors.append("duplicate paragraph id \(paragraph.id)") }
                if paragraph.sentences.isEmpty { report.errors.append("\(paragraph.id): no sentences") }
                for (index, sentence) in paragraph.sentences.enumerated() {
                    let where_ = "\(paragraph.id).s\(index + 1)"
                    if sentence.en.trimmingCharacters(in: .whitespaces).isEmpty { report.errors.append("\(where_): empty English text") }
                    for code in book.edition.translations {
                        let value = code == "uk" ? sentence.uk : sentence.ru
                        if value?.trimmingCharacters(in: .whitespaces).isEmpty ?? true {
                            report.errors.append("\(where_): missing '\(code)' translation")
                        }
                    }
                    guard book.edition.glossed else { continue }
                    let matches = GlossMatcher.match(sentence.glosses, in: sentence.en)
                    for gloss in sentence.glosses {
                        if gloss.uk.isEmpty || gloss.ru.isEmpty {
                            report.errors.append("\(where_): gloss '\(gloss.surface)' needs uk and ru")
                        }
                        if !gloss.key.isEmpty && book.lexicon[gloss.key] == nil {
                            report.errors.append("\(where_): gloss '\(gloss.surface)' refers to missing lexicon key '\(gloss.key)'")
                        }
                        if !matches.contains(where: { $0.gloss == gloss }) {
                            report.errors.append("\(where_): gloss '\(gloss.surface)' not found in the sentence")
                        }
                    }
                    for word in WordLocator.words(in: sentence.en) {
                        let lower = word.text.lowercased()
                        if functionWords.contains(lower) || word.text.allSatisfy(\.isNumber) { continue }
                        contentWords += 1
                        if matches.contains(where: { NSIntersectionRange($0.range, word.range).length > 0 }) { glossedWords += 1 }
                    }
                }
            }
        }
        if book.edition.glossed {
            for (key, entry) in book.lexicon {
                if key != entry.key { report.errors.append("lexicon key '\(key)' must equal '\(entry.key)'") }
                if entry.uk.isEmpty || entry.ru.isEmpty { report.errors.append("lexicon '\(key)' needs uk and ru") }
            }
            if contentWords > 0 {
                let coverage = Double(glossedWords) / Double(contentWords)
                report.glossCoverage = coverage
                if coverage < 0.9 {
                    report.warnings.append(String(format: "only %.0f%% of content words have glosses", coverage * 100))
                }
            }
        }
        return report
    }
}
