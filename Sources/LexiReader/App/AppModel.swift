import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import PocketKit
import LexiReaderCore
import LexiReaderStorage

/// The running module: stores, services and library state. One per `ModuleContext`.
@MainActor
@Observable
final class AppModel {
    let context: ModuleContext
    let settings: SettingsModel
    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored let reading: ReadingStore
    @ObservationIgnored let vocabulary: VocabularyStore
    @ObservationIgnored let lexicon: LexiconStore?
    @ObservationIgnored let translator = OnDeviceTranslator()
    @ObservationIgnored private(set) var lookup: LookupService?
    @ObservationIgnored let preparation: PreparationService

    var items: [BookItem] = []
    var words: [VocabularyEntry] = []
    /// A book to open in the reader (set by the library or after an import).
    var openBookID: String?
    var toast: Toast?
    /// A non-English book waiting for a decision (prepare via API / instructions).
    var pendingSource: SourceDocument?
    var isImporting = false

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var isError = false
    }

    init(context: ModuleContext) {
        self.context = context
        let directory = (try? context.ensureStorageDirectory()) ?? context.storageDirectory
        settings = SettingsModel(defaults: context.defaults)
        library = LibraryStore(directory: directory)
        reading = ReadingStore(directory: directory)
        vocabulary = VocabularyStore(directory: directory)
        lexicon = try? LexiconStore(url: directory.appendingPathComponent("lexicon.sqlite"))
        preparation = PreparationService(directory: directory.appendingPathComponent("jobs"))
        if let lexicon {
            lookup = LookupService(lexicon: lexicon, translator: translator, settings: settings)
        }
        preparation.onFinished = { [weak self] book in self?.addPrepared(book) }
        seedSampleIfNeeded(directory: directory)
        reload()
    }

    func reload() {
        items = library.items().sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        words = vocabulary.all()
    }

    /// The test book (Aesop's Fables, B1) on the very first launch.
    private func seedSampleIfNeeded(directory: URL) {
        let flag = "library.sampleSeeded"
        guard !context.defaults.bool(forKey: flag) else { return }
        context.defaults.set(true, forKey: flag)
        guard let url = Bundle.module.url(forResource: "aesops-fables.b1", withExtension: LexiBook.fileExtension),
              let book = try? LexiBookCodec.decode(Data(contentsOf: url)) else { return }
        _ = try? store(book)
    }

    // MARK: - Library

    /// Saves an edition and remembers its lexicon for offline lookups.
    @discardableResult
    private func store(_ book: LexiBook) throws -> BookItem {
        let item = try library.add(book)
        if !book.lexicon.isEmpty { try? lexicon?.add(Array(book.lexicon.values), source: book.id) }
        return item
    }

    /// Editions grouped by work, in library order.
    var works: [[BookItem]] {
        var order: [String] = []
        var groups: [String: [BookItem]] = [:]
        for item in items {
            if groups[item.workID] == nil { order.append(item.workID) }
            groups[item.workID, default: []].append(item)
        }
        return order.map { id in
            (groups[id] ?? []).sorted { levelOrder($0.level) < levelOrder($1.level) }
        }
    }

    private func levelOrder(_ level: String) -> Int {
        ["A1", "A2", "B1", "B2", "C1", "C2", Edition.originalLevel].firstIndex(of: level) ?? 99
    }

    static var importableTypes: [UTType] {
        var types: [UTType] = [.epub, .plainText, .pdf, .html, .json, .zip, .text]
        for ext in ["fb2", LexiBook.fileExtension, "md"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        isImporting = true
        Task.detached(priority: .userInitiated) {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result: Result<LexiBook, Error> = Result { try BookImporter.importBook(at: url) }
            var foreign: SourceDocument?
            if case .failure(BookImportError.notEnglish(let language)) = result, let raw = try? BookImporter.readRaw(at: url) {
                foreign = SourceDocument(raw: raw, fileName: url.lastPathComponent, language: language == "ru" ? "ru" : "uk")
            }
            let source = foreign
            await MainActor.run {
                self.isImporting = false
                switch result {
                case .success(let book):
                    do {
                        let item = try self.store(book)
                        self.reload()
                        self.show(L("lexi-reader.import.done", item.title(in: "en")))
                    } catch {
                        self.show(error.localizedDescription, isError: true)
                    }
                case .failure(let error):
                    if let source {
                        self.pendingSource = source
                    } else {
                        self.show(Self.describe(error), isError: true)
                    }
                }
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case BookImportError.unsupportedFormat(let ext): L("lexi-reader.import.error.format", ext)
        case BookImportError.empty: L("lexi-reader.import.error.empty")
        case BookImportError.invalidLexiBook(let problems): L("lexi-reader.import.error.invalid") + "\n" + problems.prefix(3).joined(separator: "\n")
        default: error.localizedDescription
        }
    }

    func delete(_ item: BookItem) {
        try? library.delete(item.id)
        reading.delete(item.id)
        reload()
    }

    func book(_ id: String) -> LexiBook? {
        try? library.book(id)
    }

    func markOpened(_ id: String, progress: Double? = nil) {
        library.update(id) { item in
            item.lastOpenedAt = Date()
            if let progress { item.progress = progress }
        }
    }

    func updateProgress(_ id: String, progress: Double) {
        library.update(id) { $0.progress = progress }
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].progress = progress }
    }

    private func addPrepared(_ book: LexiBook) {
        do {
            try store(book)
            reload()
            show(L("lexi-reader.prepare.done", book.work.title(in: "en"), book.edition.level))
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Words

    func save(_ lookup: WordLookup, sentence: Sentence, book: LexiBook) -> VocabularyEntry {
        let entry = VocabularyEntry(
            surface: lookup.surface, lemma: lookup.lemma, pos: lookup.pos,
            translations: lookup.contextual.isEmpty ? lookup.general : lookup.contextual,
            general: lookup.general.isEmpty ? nil : lookup.general,
            sentence: sentence.en,
            sentenceTranslations: sentence.uk.map { ["uk": $0, "ru": sentence.ru ?? ""] },
            bookID: book.id, bookTitle: book.work.title(in: "en"),
            level: lookup.entry?.level)
        let saved = vocabulary.save(entry)
        words = vocabulary.all()
        return saved
    }

    func isSaved(lemma: String, bookID: String) -> Bool {
        words.contains { $0.lemma.lowercased() == lemma.lowercased() && $0.bookID == bookID }
    }

    /// Sends one word (pressed by the user) to the English bot; also keeps it in the local list.
    func sendToBot(_ lookup: WordLookup, sentence: Sentence, sentenceTranslation: String?, book: LexiBook) async {
        guard let client = settings.botClient else {
            show(L("lexi-reader.bot.notConnected"), isError: true)
            return
        }
        var entry = save(lookup, sentence: sentence, book: book)
        let language = settings.translationLanguage.rawValue
        var translations = lookup.contextual.filter { !$0.value.isEmpty }
        if translations.isEmpty { translations = lookup.general }
        var sentenceTranslations = entry.sentenceTranslations
        if sentenceTranslations == nil, let sentenceTranslation { sentenceTranslations = [language: sentenceTranslation] }
        let word = BotWord(english: lookup.lemma, translations: translations, sentence: sentence.en,
                           sentenceTranslations: sentenceTranslations, book: book.work.title(in: "en"),
                           level: lookup.entry?.level ?? book.edition.cefr?.rawValue)
        do {
            let reply = try await client.add(word)
            let status: VocabularyEntry.BotStatus = reply.status == "exists" ? .exists : .added
            vocabulary.update(entry.id) {
                $0.botStatus = status
                $0.botSentAt = Date()
            }
            entry.botStatus = status
            words = vocabulary.all()
            show(status == .added ? L("lexi-reader.bot.added", reply.english) : L("lexi-reader.bot.exists", reply.english))
        } catch BotError.unauthorized {
            show(L("lexi-reader.bot.unauthorized"), isError: true)
        } catch {
            show(L("lexi-reader.bot.failed", error.localizedDescription), isError: true)
        }
    }

    func deleteWords(_ ids: Set<UUID>) {
        vocabulary.delete(ids)
        words = vocabulary.all()
    }

    func setStatus(_ status: VocabularyEntry.Status, for id: UUID) {
        vocabulary.update(id) { $0.status = status }
        words = vocabulary.all()
    }

    // MARK: - Messages

    func show(_ text: String, isError: Bool = false) {
        let toast = Toast(text: text, isError: isError)
        self.toast = toast
        Task {
            try? await Task.sleep(for: .seconds(isError ? 4 : 2.2))
            if self.toast == toast { self.toast = nil }
        }
    }
}

#if DEBUG
extension AppModel {
    /// Screenshots and manual checks in the simulator:
    /// `-lexiOpenBook <id>` opens a book, `-lexiSelectWord <chapter.paragraph.sentence.offset>` taps a word.
    func applyDebugLaunchArguments() {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "lexiOpenBook") { openBookID = id }
        if let theme = defaults.string(forKey: "lexiTheme"), let value = ReaderTheme(rawValue: theme) { settings.theme = value }
    }

    static var debugWordSelection: (Int, Int, Int, Int)? {
        let parts = (UserDefaults.standard.string(forKey: "lexiSelectWord") ?? "").split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 ? (parts[0], parts[1], parts[2], parts[3]) : nil
    }
}
#endif

/// Keeps one model per module context (created in `didLaunch` or on first open).
@MainActor
enum LexiRuntime {
    private static var models: [String: AppModel] = [:]

    static func model(for context: ModuleContext) -> AppModel {
        if let model = models[context.moduleID] { return model }
        let model = AppModel(context: context)
        models[context.moduleID] = model
        return model
    }
}

/// The module's resource bundle (tests import several modules, each with its own `Bundle.module`).
enum LexiResources {
    static var bundle: Bundle { .module }

    static var sampleBookURL: URL? {
        bundle.url(forResource: "aesops-fables.b1", withExtension: LexiBook.fileExtension)
    }
}
