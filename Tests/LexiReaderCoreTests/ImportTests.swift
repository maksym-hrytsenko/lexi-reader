import Foundation
import Testing
@testable import LexiReaderCore

func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
}

@Suite struct ImportTests {
    @Test func epubWithNavTitlesEntitiesAndDeflate() throws {
        let book = try BookImporter.importBook(at: fixture("sample.epub"))
        #expect(book.work.title["en"] == "The Small Test")
        #expect(book.work.author?["en"] == "Jane Writer")
        #expect(book.work.id == "the-small-test-jane-writer")
        #expect(book.edition.isOriginal)
        #expect(book.chapters.map { $0.title(in: "en") } == ["First Steps", "The Road Home"])
        let first = book.chapters[0].paragraphs
        #expect(first.count == 2)
        #expect(first[0].sentences.map(\.en) == ["The morning was cold and grey.", "Anna opened the old door."])
        #expect(first[1].text == "She didn’t look back.")
        #expect(book.chapters[1].paragraphs.last?.text == "The road was long & quiet.")
    }

    @Test func fb2SectionsMixedContentAndSkippedNotes() throws {
        let book = try BookImporter.importBook(at: fixture("sample.fb2"))
        #expect(book.work.title["en"] == "Short Tales")
        #expect(book.work.author?["en"] == "Mark Twain")
        #expect(book.chapters.count == 2)
        #expect(book.chapters[0].paragraphs[0].text == "Tom was very happy today.")
        #expect(book.chapters[1].paragraphs[0].kind == .heading)
        let all = book.chapters.flatMap(\.paragraphs).map(\.text).joined()
        #expect(!all.contains("must be skipped"))
    }

    @Test func plainTextChaptersAndParagraphs() throws {
        let text = """
        CHAPTER I
        The sun rose over the hills.
        It was a fine day.

        Birds were singing.

        Chapter 2
        Night came slowly.
        """
        let raw = TextReader.read(text, fallbackTitle: "Story")
        #expect(raw.chapters.map(\.title) == ["CHAPTER I", "Chapter 2"])
        #expect(raw.chapters[0].blocks.map(\.text) == ["The sun rose over the hills. It was a fine day.", "Birds were singing."])
        let book = try BookImporter.makeBook(from: raw, fileName: "story.txt")
        #expect(book.chapters[0].paragraphs[0].sentences.count == 2)
    }

    @Test func nonEnglishBookNeedsPreparation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("uk-\(UUID().uuidString).txt")
        try "Старий Петро жив на маяку біля моря. Щовечора він запалював світло для кораблів, які пливли повз.".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: BookImportError.notEnglish(detected: "uk")) { try BookImporter.importBook(at: url) }
        let raw = try BookImporter.readRaw(at: url)
        let source = SourceDocument(raw: raw, fileName: url.lastPathComponent, language: "uk")
        #expect(source.chapters.first?.paragraphs.first?.id == "c1.p1")
    }

    @Test func windows1251IsDecoded() {
        let data = "Привіт".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue))))!
        #expect(TextDecoding.decode(data) == "Привіт")
    }

    @Test func longChaptersAreSplitIntoParts() {
        let paragraph = TextBlock(kind: .paragraph, text: Array(repeating: "word", count: 500).joined(separator: " "))
        let chapter = RawBook.RawChapter(title: "Long", blocks: Array(repeating: paragraph, count: 20))
        let parts = BookImporter.splitLongChapters([chapter])
        #expect(parts.count > 1)
        #expect(parts[0].title == "Long")
        #expect(parts[1].title == "Long (2)")
    }

    @Test func pdfLinesAreRejoined() {
        let text = "This is a long line of text that wraps at the end of the page and contin-\nues on the next line here.\nShort end.\n\n12\nNew paragraph starts here."
        let blocks = PDFReader.paragraphs(fromPageText: text)
        #expect(blocks.first?.text.contains("continues on the next line") == true)
        #expect(blocks.last?.text == "New paragraph starts here.")
    }

    @Test func htmlEntitiesAndBlocks() {
        let blocks = HTMLText.blocks(from: "<p>A &amp; B&#x2014;C</p><!-- skip --><script>x()</script><h2>Title</h2><div>D<br/>E</div>")
        #expect(blocks.map(\.text) == ["A & B—C", "Title", "D", "E"])
        #expect(blocks[1].isHeading)
    }
}
