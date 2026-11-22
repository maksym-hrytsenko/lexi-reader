import Foundation

/// The text a book is prepared from: the same structure as `source.json` written by
/// `tools/lexi.py split`. Paragraph ids are stable and survive adaptation, which is what
/// keeps languages aligned and lets the assembler detect missing paragraphs.
public struct SourceDocument: Codable, Hashable, Sendable {
    public struct SourceChapter: Codable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var paragraphs: [SourceParagraph]
    }

    public struct SourceParagraph: Codable, Hashable, Sendable {
        public var id: String
        public var kind: String
        public var text: String
    }

    public var workID: String
    public var title: String
    public var author: String?
    /// "en", "uk" or "ru".
    public var language: String
    public var chapters: [SourceChapter]

    public init(workID: String, title: String, author: String?, language: String, chapters: [SourceChapter]) {
        self.workID = workID
        self.title = title
        self.author = author
        self.language = language
        self.chapters = chapters
    }

    /// From a raw import (e.g. a Ukrainian EPUB).
    public init(raw: RawBook, fileName: String, language: String) {
        let title = raw.title?.nonEmpty ?? (fileName as NSString).deletingPathExtension
        var chapters: [SourceChapter] = []
        for (index, chapter) in BookImporter.splitLongChapters(raw.chapters.filter { !$0.blocks.isEmpty }).enumerated() {
            let id = "c\(index + 1)"
            let paragraphs = chapter.blocks.enumerated().map { i, block in
                SourceParagraph(id: "\(id).p\(i + 1)", kind: block.isHeading ? "heading" : "text", text: block.text)
            }
            chapters.append(SourceChapter(id: id, title: chapter.title?.nonEmpty ?? "\(index + 1)", paragraphs: paragraphs))
        }
        self.init(workID: Slug.make(title + (raw.author.map { " " + $0 } ?? "")), title: title, author: raw.author, language: language, chapters: chapters)
    }

    /// From an English book already in the library (to rewrite it for a level).
    public init(book: LexiBook) {
        self.init(
            workID: book.work.id,
            title: book.work.title(in: "en"),
            author: book.work.author(in: "en"),
            language: "en",
            chapters: book.chapters.map { chapter in
                SourceChapter(id: chapter.id, title: chapter.title(in: "en"), paragraphs: chapter.paragraphs.map {
                    SourceParagraph(id: $0.id, kind: $0.kind.rawValue, text: $0.text)
                })
            })
    }

    public var wordCount: Int {
        chapters.reduce(0) { $0 + $1.paragraphs.reduce(0) { $0 + WordCounter.count($1.text) } }
    }
}

/// A group of consecutive paragraphs sent to the model in one request / chat message.
public struct PreparationChunk: Hashable, Sendable {
    public var id: String
    public var paragraphIDs: [String]
    /// Chapters whose title opens inside this chunk.
    public var startsChapters: [String]
    /// Text in the chunk input format ("## c1: Title", "[c1.p1] text").
    public var source: String
    public var wordCount: Int
}

public enum ChunkPlanner {
    public static let defaultWordsPerChunk = 450

    /// Splits the document into chunks of about `wordsPerChunk` source words without
    /// breaking paragraphs. Ids are zero-padded ordinals ("001").
    public static func plan(_ document: SourceDocument, wordsPerChunk: Int = defaultWordsPerChunk) -> [PreparationChunk] {
        var chunks: [PreparationChunk] = []
        var lines: [String] = []
        var ids: [String] = []
        var starts: [String] = []
        var words = 0

        func emit() {
            guard !ids.isEmpty else { return }
            let id = String(format: "%03d", chunks.count + 1)
            chunks.append(PreparationChunk(id: id, paragraphIDs: ids, startsChapters: starts,
                                           source: lines.joined(separator: "\n\n"), wordCount: words))
            lines = []; ids = []; starts = []; words = 0
        }

        for chapter in document.chapters {
            var titlePending = true
            for paragraph in chapter.paragraphs {
                let count = WordCounter.count(paragraph.text)
                if words > 0 && words + count > wordsPerChunk { emit() }
                if titlePending {
                    lines.append("## \(chapter.id): \(chapter.title)")
                    starts.append(chapter.id)
                    titlePending = false
                }
                let tag = paragraph.kind == "text" ? paragraph.id : "\(paragraph.id)|\(paragraph.kind)"
                lines.append("[\(tag)] \(paragraph.text)")
                ids.append(paragraph.id)
                words += count
            }
        }
        emit()
        return chunks
    }
}

/// The model's answer for one chunk.
public struct ChunkResult: Codable, Hashable, Sendable {
    public struct ChapterTitle: Codable, Hashable, Sendable {
        public var id: String
        public var title: [String: String]
    }

    public struct BookInfo: Codable, Hashable, Sendable {
        public var title: [String: String]?
        public var author: [String: String]?
    }

    public var chunk: String?
    /// Title and author in three languages (first chunk only).
    public var book: BookInfo?
    public var chapters: [ChapterTitle]?
    public var paragraphs: [Paragraph]
    public var lexicon: [String: LexiconEntry]?

    /// Parses a model reply: tolerates ```json fences and text around the object.
    public static func parse(_ reply: String) throws -> ChunkResult {
        try JSONDecoder().decode(ChunkResult.self, from: Data(JSONExtractor.object(in: reply).utf8))
    }

    /// Problems of this result against its chunk (missing/extra/reordered paragraphs, bad keys).
    public func problems(for chunk: PreparationChunk) -> [String] {
        var problems: [String] = []
        let ids = paragraphs.map(\.id)
        let missing = chunk.paragraphIDs.filter { !ids.contains($0) }
        let extra = ids.filter { !chunk.paragraphIDs.contains($0) }
        if !missing.isEmpty { problems.append("missing paragraphs: \(missing.joined(separator: ", "))") }
        if !extra.isEmpty { problems.append("unexpected paragraphs: \(extra.joined(separator: ", "))") }
        if missing.isEmpty, extra.isEmpty, ids != chunk.paragraphIDs { problems.append("paragraph order differs from the source") }
        if Set(ids).count != ids.count { problems.append("duplicate paragraph ids") }
        for paragraph in paragraphs where paragraph.sentences.isEmpty { problems.append("\(paragraph.id): no sentences") }
        return problems
    }
}

public enum JSONExtractor {
    /// The outermost JSON object in `text` (strips code fences and chatter).
    public static func object(in text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return text }
        return String(text[start...end])
    }
}

public enum BookAssembler {
    public enum AssemblyError: LocalizedError, Equatable {
        case missingParagraphs([String])

        public var errorDescription: String? {
            switch self {
            case .missingParagraphs(let ids): "Missing paragraphs: " + ids.prefix(10).joined(separator: ", ")
            }
        }
    }

    /// Builds the edition from the source and all chunk results.
    public static func assemble(source: SourceDocument, results: [ChunkResult], level: String,
                                producedBy: Producer) throws -> LexiBook {
        var paragraphsByID: [String: Paragraph] = [:]
        var chapterTitles: [String: [String: String]] = [:]
        var lexicon: [String: LexiconEntry] = [:]
        var info: ChunkResult.BookInfo?
        for result in results {
            if info == nil, let book = result.book { info = book }
            for paragraph in result.paragraphs where paragraphsByID[paragraph.id] == nil {
                paragraphsByID[paragraph.id] = paragraph
            }
            for chapter in result.chapters ?? [] where chapterTitles[chapter.id] == nil {
                chapterTitles[chapter.id] = chapter.title
            }
            for entry in (result.lexicon ?? [:]).values where lexicon[entry.key] == nil {
                lexicon[entry.key] = entry
            }
        }
        var missing: [String] = []
        var chapters: [Chapter] = []
        for chapter in source.chapters {
            var paragraphs: [Paragraph] = []
            for paragraph in chapter.paragraphs {
                if let result = paragraphsByID[paragraph.id] { paragraphs.append(result) } else { missing.append(paragraph.id) }
            }
            var title = chapterTitles[chapter.id] ?? [:]
            if title["en"] == nil { title["en"] = chapter.title }
            chapters.append(Chapter(id: chapter.id, title: title, paragraphs: paragraphs))
        }
        guard missing.isEmpty else { throw AssemblyError.missingParagraphs(missing) }

        var workTitle = info?.title ?? [:]
        if workTitle[source.language] == nil { workTitle[source.language] = source.title }
        if workTitle["en"] == nil { workTitle["en"] = source.title }
        let author = info?.author ?? source.author.map { [source.language: $0] }
        let work = Work(id: source.workID, title: workTitle, author: author, originalLanguage: source.language)
        let glossed = chapters.contains { $0.paragraphs.contains { $0.sentences.contains { !$0.glosses.isEmpty } } }
        let edition = Edition(level: level, translations: ["uk", "ru"], glossed: glossed, producedBy: producedBy)
        return LexiBook(work: work, edition: edition, chapters: chapters, lexicon: lexicon)
    }
}
