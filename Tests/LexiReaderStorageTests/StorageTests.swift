import Foundation
import Testing
@testable import LexiReaderStorage
@testable import LexiReaderCore

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lexi-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func sampleBook(level: String = Edition.originalLevel) -> LexiBook {
    let sentence = Sentence(en: "He gave up the fight.", uk: "Він здався.", ru: "Он сдался.",
                            g: [Gloss(surface: "gave up", key: "give up|phrasal verb", uk: "здався", ru: "сдался")])
    return LexiBook(
        work: Work(id: "test-book", title: ["en": "Test Book", "uk": "Тестова книга"], originalLanguage: "en"),
        edition: Edition(level: level, translations: ["uk", "ru"], glossed: true),
        chapters: [
            Chapter(id: "c1", title: ["en": "One"], paragraphs: [Paragraph(id: "c1.p1", sentences: [sentence])]),
            Chapter(id: "c2", title: ["en": "Two"], paragraphs: [Paragraph(id: "c2.p1", sentences: [Sentence(en: "Short text here.")])]),
        ],
        lexicon: ["give up|phrasal verb": LexiconEntry(lemma: "give up", pos: "phrasal verb", uk: "здаватися", ru: "сдаваться")])
}

@Suite struct LibraryTests {
    @Test func addLoadReplaceDelete() throws {
        let store = LibraryStore(directory: temporaryDirectory())
        try store.add(sampleBook())
        try store.add(sampleBook(level: "B1"))
        #expect(store.items().map(\.id).sorted() == ["test-book.b1", "test-book.original"])
        store.update("test-book.b1") { $0.progress = 0.5 }
        try store.add(sampleBook(level: "B1")) // re-import keeps progress
        #expect(store.items().first { $0.id == "test-book.b1" }?.progress == 0.5)
        #expect(try store.book("test-book.b1").chapters.count == 2)
        try store.delete("test-book.b1")
        #expect(store.items().map(\.id) == ["test-book.original"])
    }

    @Test func readingStateAndProgress() {
        let directory = temporaryDirectory()
        let store = ReadingStore(directory: directory)
        var state = store.state(for: "x")
        #expect(state.position == .start)
        state.position = ReadingPosition(chapter: 1, paragraph: 0)
        state.bookmarks.append(Bookmark(position: state.position, chapterTitle: "Two", snippet: "Short"))
        store.save(state, for: "x")
        #expect(ReadingStore(directory: directory).state(for: "x").bookmarks.count == 1)
        let progress = ProgressCalculator.progress(of: ReadingPosition(chapter: 1, paragraph: 0), in: sampleBook())
        #expect(abs(progress - 5.0 / 8.0) < 0.001)
    }
}

@Suite struct VocabularyTests {
    func entry(_ lemma: String, book: String = "b") -> VocabularyEntry {
        VocabularyEntry(surface: lemma, lemma: lemma, pos: "noun", translations: ["uk": "переклад, \"цитата\""], general: nil,
                        sentence: "A \(lemma), here.", sentenceTranslations: nil, bookID: book, bookTitle: "Book", level: "B1")
    }

    @Test func sameLemmaInSameBookIsUpdated() {
        let store = VocabularyStore(directory: temporaryDirectory())
        let first = store.save(entry("cat"))
        store.update(first.id) { $0.status = .learned }
        store.save(entry("Cat"))
        store.save(entry("cat", book: "other"))
        let all = store.all()
        #expect(all.count == 2)
        #expect(all.first { $0.bookID == "b" }?.status == .learned)
        #expect(store.knownForms().contains("cat"))
    }

    @Test func exports() throws {
        let csv = VocabularyExporter.csv([entry("cat")], language: .uk)
        #expect(csv.hasPrefix("english,translation,example,level"))
        #expect(csv.contains("\"переклад, \"\"цитата\"\"\""))
        let json = try JSONSerialization.jsonObject(with: VocabularyExporter.json([entry("cat")])) as! [String: Any]
        #expect(json["format"] as? String == "lexi-words")
        #expect((json["words"] as? [[String: Any]])?.first?["english"] as? String == "cat")
    }
}

@Suite struct LexiconStoreTests {
    @Test func entriesByLemmaAndCache() throws {
        let store = try LexiconStore(url: temporaryDirectory().appendingPathComponent("lexicon.sqlite"))
        try store.add([
            LexiconEntry(lemma: "light", pos: "noun", uk: "світло", ru: "свет"),
            LexiconEntry(lemma: "light", pos: "adjective", uk: "легкий", ru: "лёгкий"),
        ], source: "book")
        try store.add([LexiconEntry(lemma: "light", pos: "noun", uk: "інше", ru: "другое")], source: "book2")
        #expect(store.entryCount == 2)
        #expect(store.entry(key: "light|noun")?.uk == "світло") // first one wins without overwrite
        #expect(store.entries(lemma: "Light", pos: "adjective").first?.uk == "легкий")
        store.cache(["uk": "так"], key: LexiconStore.key("ctx", "Yes", "abc"))
        #expect(store.cached([String: String].self, key: "ctx|yes|abc")?["uk"] == "так")
        try store.clearCache()
        #expect(store.cacheCount == 0)
    }
}

@Suite struct BotOutboxTests {
    func word(_ english: String, sentence: String = "He gave up.") -> BotWord {
        BotWord(english: english, translations: ["uk": "здався"], sentence: sentence, book: "Test Book")
    }

    @Test func queueKeepsOrderDeduplicatesAndPersists() {
        let directory = temporaryDirectory()
        let outbox = BotOutbox(directory: directory)
        #expect(outbox.all().isEmpty)
        let first = outbox.enqueue(QueuedBotWord(entryID: UUID(), word: word("give up"), queuedAt: Date(timeIntervalSince1970: 1)))
        outbox.enqueue(QueuedBotWord(entryID: nil, word: word("fight", sentence: "A fight."), queuedAt: Date(timeIntervalSince1970: 2)))
        // The same word from the same sentence is queued once.
        let again = outbox.enqueue(QueuedBotWord(entryID: nil, word: word("Give up"), queuedAt: Date(timeIntervalSince1970: 3)))
        #expect(again.id == first.id)
        #expect(BotOutbox(directory: directory).all().map(\.word.english) == ["Give up", "fight"])
        outbox.markAttempt(first.id)
        #expect(outbox.all().first?.attempts == 1)
        outbox.remove(first.id)
        outbox.remove(outbox.all()[0].id)
        #expect(outbox.count == 0)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("bot-outbox.json").path))
    }

    @Test func queuedStatusRoundTrips() {
        let store = VocabularyStore(directory: temporaryDirectory())
        let saved = store.save(VocabularyEntry(surface: "gave", lemma: "give up", pos: nil, translations: ["uk": "здався"], general: nil,
                                               sentence: "He gave up.", sentenceTranslations: nil, bookID: "b", bookTitle: "B", level: nil))
        store.update(saved.id) { $0.botStatus = .queued }
        #expect(store.all().first?.botStatus == .queued)
    }
}

