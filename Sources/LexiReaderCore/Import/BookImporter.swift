import Foundation
import NaturalLanguage
#if canImport(PDFKit)
import PDFKit
#endif

/// A book as read from a file, before it is turned into a `LexiBook`.
public struct RawBook: Equatable, Sendable {
    public struct RawChapter: Equatable, Sendable {
        public var title: String?
        public var blocks: [TextBlock]

        public init(title: String?, blocks: [TextBlock]) {
            self.title = title
            self.blocks = blocks
        }
    }

    public var title: String?
    public var author: String?
    /// Language declared in the file metadata, if any.
    public var declaredLanguage: String?
    public var chapters: [RawChapter]

    public init(title: String?, author: String?, declaredLanguage: String?, chapters: [RawChapter]) {
        self.title = title
        self.author = author
        self.declaredLanguage = declaredLanguage
        self.chapters = chapters
    }
}

public enum BookImportError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case empty
    case unreadable(String)
    /// The text is not English: it has to be prepared (translated/adapted) first.
    case notEnglish(detected: String)
    case invalidLexiBook([String])

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): "Unsupported format: .\(ext)"
        case .empty: "The book has no text"
        case .unreadable(let reason): "Cannot read the file: \(reason)"
        case .notEnglish(let lang): "The book is in '\(lang)', not English"
        case .invalidLexiBook(let problems): "Invalid lexi-book: " + problems.prefix(5).joined(separator: "; ")
        }
    }
}

public enum BookImporter {
    public static let supportedExtensions = ["epub", "fb2", "zip", "txt", "text", "md", "pdf", "html", "htm", "xhtml", LexiBook.fileExtension, "json"]

    /// Reads any supported file into a `LexiBook`. Plain books become an "original" edition
    /// with English sentences only; `.lexibook` files are decoded and validated.
    public static func importBook(at url: URL, today: Date = Date()) throws -> LexiBook {
        let ext = url.pathExtension.lowercased()
        if ext == LexiBook.fileExtension || ext == "json" {
            let book = try LexiBookCodec.decode(Data(contentsOf: url))
            let problems = LexiBookValidator.validate(book).errors
            guard problems.isEmpty else { throw BookImportError.invalidLexiBook(problems) }
            return book
        }
        let raw = try readRaw(at: url)
        return try makeBook(from: raw, fileName: url.lastPathComponent, today: today)
    }

    public static func readRaw(at url: URL) throws -> RawBook {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "epub":
            return try EPUBReader.read(ZipArchive(url: url))
        case "fb2":
            return try FB2Reader.read(Data(contentsOf: url))
        case "zip":
            let zip = try ZipArchive(url: url)
            if let fb2 = zip.entries.first(where: { $0.path.lowercased().hasSuffix(".fb2") }) {
                return try FB2Reader.read(zip.contents(of: fb2))
            }
            if zip.entry("META-INF/container.xml") != nil { return try EPUBReader.read(zip) }
            throw BookImportError.unsupportedFormat("zip")
        case "txt", "text", "md":
            return TextReader.read(TextDecoding.decode(try Data(contentsOf: url)), fallbackTitle: url.deletingPathExtension().lastPathComponent)
        case "html", "htm", "xhtml":
            let html = TextDecoding.decode(try Data(contentsOf: url))
            return HTMLReader.read(html, fallbackTitle: url.deletingPathExtension().lastPathComponent)
        case "pdf":
            return try PDFReader.read(url)
        default:
            throw BookImportError.unsupportedFormat(ext)
        }
    }

    /// Turns a raw book into an "original" English edition: sentences split, long chapters
    /// divided into parts so the reader never lays out a huge text at once.
    public static func makeBook(from raw: RawBook, fileName: String, today: Date = Date()) throws -> LexiBook {
        let chapters = raw.chapters.filter { !$0.blocks.isEmpty }
        guard !chapters.isEmpty else { throw BookImportError.empty }

        let sample = chapters.flatMap(\.blocks).prefix(60).map(\.text).joined(separator: " ")
        let detected = LanguageDetector.detect(sample) ?? raw.declaredLanguage ?? "en"
        guard detected == "en" else { throw BookImportError.notEnglish(detected: detected) }

        let title = raw.title?.nonEmpty ?? (fileName as NSString).deletingPathExtension
        var result: [Chapter] = []
        for (index, chapter) in splitLongChapters(chapters).enumerated() {
            let chapterID = "c\(index + 1)"
            var paragraphs: [Paragraph] = []
            for block in chapter.blocks {
                let sentences = SentenceSplitter.split(block.text).map { Sentence(en: $0) }
                guard !sentences.isEmpty else { continue }
                paragraphs.append(Paragraph(id: "\(chapterID).p\(paragraphs.count + 1)",
                                            kind: block.isHeading ? .heading : .text, sentences: sentences))
            }
            guard !paragraphs.isEmpty else { continue }
            let chapterTitle = chapter.title?.nonEmpty ?? "\(index + 1)"
            result.append(Chapter(id: chapterID, title: ["en": chapterTitle], paragraphs: paragraphs))
        }
        guard !result.isEmpty else { throw BookImportError.empty }

        var author: [String: String]?
        if let name = raw.author?.nonEmpty { author = ["en": name] }
        let work = Work(id: Slug.make(title + (raw.author.map { " " + $0 } ?? "")), title: ["en": title], author: author, originalLanguage: "en")
        let date = ISO8601DateFormatter.dateOnly.string(from: today)
        let edition = Edition(level: Edition.originalLevel, producedBy: Producer(method: "import", date: date, source: fileName))
        return LexiBook(work: work, edition: edition, chapters: result)
    }

    static let maxChapterWords = 6000

    static func splitLongChapters(_ chapters: [RawBook.RawChapter]) -> [RawBook.RawChapter] {
        var result: [RawBook.RawChapter] = []
        for chapter in chapters {
            let words = chapter.blocks.reduce(0) { $0 + WordCounter.count($1.text) }
            guard words > maxChapterWords else { result.append(chapter); continue }
            var part: [TextBlock] = []
            var partWords = 0
            var partIndex = 1
            func emit() {
                guard !part.isEmpty else { return }
                let base = chapter.title ?? ""
                let title = base.isEmpty ? nil : (partIndex == 1 ? base : "\(base) (\(partIndex))")
                result.append(RawBook.RawChapter(title: title, blocks: part))
                part = []
                partWords = 0
                partIndex += 1
            }
            for block in chapter.blocks {
                part.append(block)
                partWords += WordCounter.count(block.text)
                if partWords >= maxChapterWords / 2 && partWords >= 2500 { emit() }
            }
            emit()
        }
        return result
    }
}

public enum LanguageDetector {
    /// "en", "uk", "ru", ... or nil for too little text.
    public static func detect(_ text: String) -> String? {
        guard WordCounter.count(text) >= 3 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4000)))
        return recognizer.dominantLanguage?.rawValue
    }
}

public enum TextDecoding {
    /// UTF-8 / UTF-16 (BOM) / Windows-1251 / Latin-1, in that order.
    public static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) { return s }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        let cp1251 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue)))
        if let s = String(data: data, encoding: cp1251), s.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) { return s }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Plain text

public enum TextReader {
    static let chapterPattern = try! NSRegularExpression(
        pattern: #"^\s*((chapter|part|book|prologue|epilogue|глава|розділ|частина|часть|пролог|епілог|эпилог)\b.{0,80}|[IVXLC]{1,7}\.?|\d{1,3}\.?|#{1,3} .{1,80})\s*$"#,
        options: [.caseInsensitive])

    public static func read(_ text: String, fallbackTitle: String) -> RawBook {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let hasBlankLines = lines.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }

        var chapters: [RawBook.RawChapter] = []
        var currentTitle: String?
        var blocks: [TextBlock] = []
        var buffer: [String] = []

        func flushParagraph() {
            let joined = buffer.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !joined.isEmpty { blocks.append(TextBlock(kind: .paragraph, text: joined)) }
            buffer = []
        }
        func flushChapter() {
            flushParagraph()
            if !blocks.isEmpty || currentTitle != nil { chapters.append(RawBook.RawChapter(title: currentTitle, blocks: blocks)) }
            blocks = []
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushParagraph(); continue }
            let range = NSRange(line.startIndex..., in: line)
            if line.count <= 80, chapterPattern.firstMatch(in: line, range: range) != nil {
                flushChapter()
                currentTitle = line.hasPrefix("#") ? line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) : line
                continue
            }
            buffer.append(line)
            if !hasBlankLines { flushParagraph() }
        }
        flushChapter()
        if chapters.count == 1, chapters[0].title == nil { chapters[0].title = nil }
        return RawBook(title: fallbackTitle, author: nil, declaredLanguage: nil, chapters: chapters)
    }
}

// MARK: - HTML

public enum HTMLReader {
    public static func read(_ html: String, fallbackTitle: String) -> RawBook {
        let titlePattern = try! NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        var title = fallbackTitle
        if let match = titlePattern.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html) {
            title = HTMLText.normalizeWhitespace(HTMLText.decodeEntities(String(html[range]))).nonEmpty ?? fallbackTitle
        }
        var chapters: [RawBook.RawChapter] = []
        var current = RawBook.RawChapter(title: nil, blocks: [])
        for block in HTMLText.blocks(from: html) {
            if case .heading(let level) = block.kind, level <= 2 {
                if !current.blocks.isEmpty { chapters.append(current) }
                current = RawBook.RawChapter(title: block.text, blocks: [])
            } else {
                current.blocks.append(block)
            }
        }
        if !current.blocks.isEmpty { chapters.append(current) }
        return RawBook(title: title, author: nil, declaredLanguage: nil, chapters: chapters)
    }
}

// MARK: - EPUB

public enum EPUBReader {
    public static func read(_ zip: ZipArchive) throws -> RawBook {
        let container = try XMLTree.parse(zip.contents(of: "META-INF/container.xml"))
        guard let opfPath = container.first("rootfile")?.attributes["full-path"] else {
            throw BookImportError.unreadable("no OPF in container.xml")
        }
        let opf = try XMLTree.parse(zip.contents(of: opfPath))
        let base = (opfPath as NSString).deletingLastPathComponent

        let title = opf.first("title")?.text.nonEmpty
        let author = opf.all("creator").map(\.text).filter { !$0.isEmpty }.joined(separator: ", ").nonEmpty
        let language = opf.first("language")?.text.nonEmpty.map { String($0.prefix(2)).lowercased() }

        var manifest: [String: (href: String, properties: String, mediaType: String)] = [:]
        for item in opf.all("item") {
            guard let id = item.attributes["id"], let href = item.attributes["href"] else { continue }
            manifest[id] = (href.removingPercentEncoding ?? href, item.attributes["properties"] ?? "", item.attributes["media-type"] ?? "")
        }
        let spine = opf.all("itemref").compactMap { $0.attributes["idref"] }.compactMap { manifest[$0]?.href }

        // Chapter titles from the EPUB 3 nav document or the EPUB 2 NCX.
        var tocTitles: [String: String] = [:]
        if let nav = manifest.values.first(where: { $0.properties.contains("nav") }),
           let data = try? zip.contents(of: join(base, nav.href)) {
            tocTitles = navTitles(TextDecoding.decode(data), relativeTo: (nav.href as NSString).deletingLastPathComponent)
        } else if let ncx = manifest.values.first(where: { $0.mediaType == "application/x-dtbncx+xml" }),
                  let data = try? zip.contents(of: join(base, ncx.href)), let tree = try? XMLTree.parse(data) {
            let ncxDir = (ncx.href as NSString).deletingLastPathComponent
            for point in tree.all("navPoint") {
                guard let src = point.first("content")?.attributes["src"],
                      let label = point.first("text")?.text.nonEmpty else { continue }
                let file = join(ncxDir, String(src.split(separator: "#").first ?? ""))
                if tocTitles[file] == nil { tocTitles[file] = label }
            }
        }

        var chapters: [RawBook.RawChapter] = []
        for href in spine {
            guard let data = try? zip.contents(of: join(base, href)) else { continue }
            var blocks = HTMLText.blocks(from: TextDecoding.decode(data))
            guard blocks.contains(where: { !$0.isHeading }) else { continue }
            var chapterTitle = tocTitles[href]
            if let first = blocks.first, first.isHeading {
                if chapterTitle == nil { chapterTitle = first.text }
                if first.text == chapterTitle { blocks.removeFirst() }
            }
            chapters.append(RawBook.RawChapter(title: chapterTitle, blocks: blocks))
        }
        return RawBook(title: title, author: author, declaredLanguage: language, chapters: chapters)
    }

    static func join(_ base: String, _ path: String) -> String {
        let combined = base.isEmpty ? path : base + "/" + path
        var parts: [Substring] = []
        for part in combined.split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    static func navTitles(_ html: String, relativeTo dir: String) -> [String: String] {
        let pattern = try! NSRegularExpression(pattern: ##"<a[^>]*href="([^"#]+)[^"]*"[^>]*>(.*?)</a>"##, options: [.caseInsensitive, .dotMatchesLineSeparators])
        var titles: [String: String] = [:]
        for match in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let hrefRange = Range(match.range(at: 1), in: html), let textRange = Range(match.range(at: 2), in: html) else { continue }
            let label = HTMLText.normalizeWhitespace(HTMLText.decodeEntities(
                String(html[textRange]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)))
            let file = join(dir, String(html[hrefRange]).removingPercentEncoding ?? String(html[hrefRange]))
            if !label.isEmpty, titles[file] == nil { titles[file] = label }
        }
        return titles
    }
}

// MARK: - FB2

public enum FB2Reader {
    public static func read(_ data: Data) throws -> RawBook {
        let tree = try XMLTree.parse(data)
        let titleInfo = tree.first("title-info")
        let title = titleInfo?.first("book-title")?.text.nonEmpty
        let author = titleInfo?.all("author").map { a in
            [a.first("first-name")?.text, a.first("last-name")?.text].compactMap { $0?.nonEmpty }.joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: ", ").nonEmpty
        let language = titleInfo?.first("lang")?.text.nonEmpty

        var chapters: [RawBook.RawChapter] = []
        let bodies = tree.all("body").filter { $0.attributes["name"] == nil } // skip notes/comments bodies
        for body in bodies {
            let sections = body.children.filter { $0.name == "section" }
            if sections.isEmpty {
                chapters.append(RawBook.RawChapter(title: nil, blocks: blocks(of: body)))
            }
            for section in sections { collect(section, into: &chapters) }
        }
        return RawBook(title: title, author: author, declaredLanguage: language, chapters: chapters)
    }

    /// A section with nested sections becomes several chapters; otherwise one.
    static func collect(_ section: XMLTree.Node, into chapters: inout [RawBook.RawChapter]) {
        let title = section.children.first { $0.name == "title" }.map { node in
            node.all("p").map(\.text).filter { !$0.isEmpty }.joined(separator: ". ")
        }?.nonEmpty
        let nested = section.children.filter { $0.name == "section" }
        if nested.isEmpty {
            chapters.append(RawBook.RawChapter(title: title, blocks: blocks(of: section)))
        } else {
            let own = blocks(of: section, includeNested: false)
            if !own.isEmpty { chapters.append(RawBook.RawChapter(title: title, blocks: own)) }
            for child in nested { collect(child, into: &chapters) }
        }
    }

    static func blocks(of node: XMLTree.Node, includeNested: Bool = true) -> [TextBlock] {
        var result: [TextBlock] = []
        for child in node.children {
            switch child.name {
            case "p", "v", "text-author":
                if !child.text.isEmpty { result.append(TextBlock(kind: .paragraph, text: child.text)) }
            case "subtitle":
                if !child.text.isEmpty { result.append(TextBlock(kind: .heading(level: 3), text: child.text)) }
            case "title", "image", "binary":
                continue
            case "section":
                if includeNested { result += blocks(of: child) }
            default:
                result += blocks(of: child, includeNested: includeNested)
            }
        }
        return result
    }
}

// MARK: - PDF

public enum PDFReader {
    public static func read(_ url: URL) throws -> RawBook {
        #if canImport(PDFKit)
        guard let document = PDFDocument(url: url) else { throw BookImportError.unreadable("not a PDF") }
        let attributes = document.documentAttributes ?? [:]
        let title = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.nonEmpty
        let author = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?.nonEmpty

        var pages: [String] = []
        for index in 0..<document.pageCount {
            pages.append(document.page(at: index)?.string ?? "")
        }
        guard pages.contains(where: { WordCounter.count($0) > 0 }) else {
            throw BookImportError.unreadable("the PDF has no text layer (scanned pages)")
        }

        // Chapters from the outline when there is one, otherwise every 10 pages.
        var starts: [(page: Int, title: String?)] = []
        if let root = document.outlineRoot {
            for i in 0..<root.numberOfChildren {
                if let item = root.child(at: i), let page = item.destination?.page {
                    starts.append((document.index(for: page), item.label))
                }
            }
        }
        if starts.isEmpty || starts.first?.page != 0 {
            if starts.isEmpty {
                starts = stride(from: 0, to: pages.count, by: 10).map { ($0, "\($0 + 1)–\(min($0 + 10, pages.count))") }
            } else {
                starts.insert((0, nil), at: 0)
            }
        }
        var chapters: [RawBook.RawChapter] = []
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1].page : pages.count
            guard start.page < end else { continue }
            let text = pages[start.page..<end].joined(separator: "\n")
            chapters.append(RawBook.RawChapter(title: start.title, blocks: paragraphs(fromPageText: text)))
        }
        return RawBook(title: title, author: author, declaredLanguage: nil, chapters: chapters)
        #else
        throw BookImportError.unsupportedFormat("pdf")
        #endif
    }

    /// Re-joins hard-wrapped PDF lines into paragraphs.
    public static func paragraphs(fromPageText text: String) -> [TextBlock] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let lengths = lines.map(\.count).filter { $0 > 20 }.sorted()
        let typical = lengths.isEmpty ? 60 : lengths[lengths.count * 3 / 4]
        var blocks: [TextBlock] = []
        var current = ""
        for line in lines {
            if line.isEmpty || Int(line) != nil { // blank lines and bare page numbers
                if !current.isEmpty { blocks.append(TextBlock(kind: .paragraph, text: current)); current = "" }
                continue
            }
            if current.hasSuffix("-") {
                current.removeLast()
                current += line
            } else {
                current += current.isEmpty ? line : " " + line
            }
            let endsSentence = line.last.map { ".!?…»\"”:".contains($0) } ?? false
            if endsSentence && Double(line.count) < Double(typical) * 0.8 {
                blocks.append(TextBlock(kind: .paragraph, text: current))
                current = ""
            }
        }
        if !current.isEmpty { blocks.append(TextBlock(kind: .paragraph, text: current)) }
        return blocks
    }
}

// MARK: - Helpers

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension ISO8601DateFormatter {
    static let dateOnly: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }()
}
