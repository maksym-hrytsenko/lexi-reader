import Foundation
import Testing
@testable import LexiReaderCore

@Suite struct FormatTests {
    @Test func preparedBookDecodesAndValidates() throws {
        let book = try BookImporter.importBook(at: fixture("lighthouse-keeper.b1.lexibook"))
        #expect(book.id == "lighthouse-keeper.b1")
        #expect(book.edition.glossed)
        #expect(book.hasTranslations(.uk) && book.hasTranslations(.ru))
        let report = LexiBookValidator.validate(book)
        #expect(report.errors.isEmpty, "\(report.errors)")
        #expect(report.glossCoverage == 1)
        let first = book.chapters[0].paragraphs[0].sentences[0]
        #expect(first.glosses[0] == Gloss(surface: "Old", key: "old|adjective", uk: "Старий", ru: "Старый"))
        #expect(book.lexicon["turn on|phrasal verb"]?.forms?.contains("turned on") == true)
    }

    @Test func roundTripKeepsCompactGlosses() throws {
        let book = try BookImporter.importBook(at: fixture("lighthouse-keeper.b1.lexibook"))
        let data = try LexiBookCodec.encode(book)
        #expect(String(decoding: data, as: UTF8.self).contains(#"["Old","old|adjective","Старий","Старый"]"#))
        #expect(try LexiBookCodec.decode(data) == book)
    }

    @Test func validatorFindsProblems() throws {
        var book = try BookImporter.importBook(at: fixture("lighthouse-keeper.b1.lexibook"))
        book.chapters[0].paragraphs[0].sentences[0].ru = nil
        book.chapters[0].paragraphs[0].sentences[0].g?[2] = Gloss(surface: "lives", key: "live|verb", uk: "жив", ru: "жил")
        book.chapters[0].paragraphs[0].sentences[1].g?[1].key = "missing|verb"
        book.chapters[1].paragraphs[0].id = "c1.p1"
        let errors = LexiBookValidator.validate(book).errors
        #expect(errors.contains { $0.contains("missing 'ru' translation") })
        #expect(errors.contains { $0.contains("'lives' not found") })
        #expect(errors.contains { $0.contains("missing lexicon key 'missing|verb'") })
        #expect(errors.contains { $0.contains("duplicate paragraph id c1.p1") })
    }

    @Test func plannerKeepsParagraphsWhole() throws {
        let source = try JSONDecoder().decode(SourceDocument.self, from: Data(contentsOf: fixture("aesop-source.json")))
        let chunks = ChunkPlanner.plan(source, wordsPerChunk: 60)
        #expect(chunks.count == 3)
        #expect(chunks.map(\.id) == ["001", "002", "003"])
        #expect(chunks.flatMap(\.paragraphIDs) == source.chapters.flatMap { $0.paragraphs.map(\.id) })
        #expect(chunks[0].source.hasPrefix("## c1: The Fox and the Grapes\n\n[c1.p1] A FAMISHED FOX"))
        #expect(chunks[1].startsChapters == ["c2"])
    }

    @Test func assemblerBuildsTheSameBookAsTheScript() throws {
        let source = try JSONDecoder().decode(SourceDocument.self, from: Data(contentsOf: fixture("aesop-source.json")))
        let reply = "```json\n" + (try String(contentsOf: fixture("aesop-result-001.json"), encoding: .utf8)) + "\n```"
        let result = try ChunkResult.parse(reply)
        let chunk = ChunkPlanner.plan(source).first!
        #expect(result.problems(for: chunk).isEmpty)
        let book = try BookAssembler.assemble(source: source, results: [result], level: "B1", producedBy: Producer(method: "subscription"))
        #expect(book.work.title["uk"] == "Байки Езопа")
        #expect(book.work.author?["en"] == "Aesop")
        #expect(book.chapters[1].title["ru"] == "Заяц и черепаха")
        #expect(LexiBookValidator.validate(book).errors.isEmpty)
    }

    @Test func chunkProblemsAreReported() throws {
        let source = try JSONDecoder().decode(SourceDocument.self, from: Data(contentsOf: fixture("aesop-source.json")))
        var result = try ChunkResult.parse(String(contentsOf: fixture("aesop-result-001.json"), encoding: .utf8))
        result.paragraphs.removeLast()
        let problems = result.problems(for: ChunkPlanner.plan(source).first!)
        #expect(problems == ["missing paragraphs: c2.p2"])
    }

    @Test func promptsAreFilled() {
        let system = PromptLibrary.adaptationSystem(level: "A2", sourceLanguage: "uk")
        #expect(system.contains("Translate the Ukrainian text into English"))
        #expect(system.contains("about the 1,500 most frequent English words"))
        #expect(!system.contains("{{"))
        let english = PromptLibrary.adaptationSystem(level: "original", sourceLanguage: "en")
        #expect(english.contains("Take the English text as it is"))
    }

    /// tools/lexi.py keeps its own copy of the function word list.
    @Test func pythonFunctionWordsMatch() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../tools/lexi.py").standardized
        let text = try String(contentsOf: script, encoding: .utf8)
        let block = text.components(separatedBy: "FUNCTION_WORDS = set(\"\"\"")[1].components(separatedBy: "\"\"\"")[0]
        let words = Set(block.split(whereSeparator: \.isWhitespace).map(String.init))
        #expect(words == LexiBookValidator.functionWords)
    }
}
