import Foundation
import Network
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
    @ObservationIgnored let outbox: BotOutbox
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
    /// Words waiting in the outbox for a connection.
    var queuedBotWords = 0
    @ObservationIgnored private var isFlushingOutbox = false
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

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
        outbox = BotOutbox(directory: directory)
        lexicon = try? LexiconStore(url: directory.appendingPathComponent("lexicon.sqlite"))
        preparation = PreparationService(directory: directory.appendingPathComponent("jobs"))
        if let lexicon {
            lookup = LookupService(lexicon: lexicon, translator: translator, settings: settings)
        }
        preparation.onFinished = { [weak self] book in self?.addPrepared(book) }
        seedSampleIfNeeded(directory: directory)
        reload()
        queuedBotWords = outbox.count
        watchNetwork()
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

    /// What happened to a word sent to the bot (shown in the word card and as a toast).
    enum BotSendOutcome: Equatable {
        case added(String)
        case exists(String)
        /// No connection: the word waits in the outbox and is sent automatically later.
        case queued
        case notConfigured
        case failed(String)

        var message: String {
            switch self {
            case .added(let word): L("lexi-reader.bot.added", word)
            case .exists(let word): L("lexi-reader.bot.exists", word)
            case .queued: L("lexi-reader.bot.queued")
            case .notConfigured: L("lexi-reader.bot.notConnected")
            case .failed(let message): message
            }
        }

        var isError: Bool {
            switch self {
            case .notConfigured, .failed: true
            default: false
            }
        }
    }

    /// Sends one word (pressed by the user) to the English bot; also keeps it in the local list.
    /// Without a connection the word goes to the outbox and is delivered when the network is back.
    @discardableResult
    func sendToBot(_ lookup: WordLookup, sentence: Sentence, sentenceTranslation: String?, book: LexiBook) async -> BotSendOutcome {
        guard let client = settings.botClient else {
            show(BotSendOutcome.notConfigured.message, isError: true)
            return .notConfigured
        }
        let entry = save(lookup, sentence: sentence, book: book)
        let word = Self.botWord(lookup, entry: entry, sentence: sentence, sentenceTranslation: sentenceTranslation,
                                language: settings.translationLanguage, book: book)
        let outcome: BotSendOutcome
        do {
            let reply = try await client.add(word)
            outcome = record(reply, for: entry.id)
            Task { await flushBotOutbox() }
        } catch where BotError.isRetryable(error) {
            outbox.enqueue(QueuedBotWord(entryID: entry.id, word: word))
            setBotStatus(.queued, for: entry.id, sentAt: nil)
            queuedBotWords = outbox.count
            outcome = .queued
        } catch {
            outcome = .failed(Self.describeBotError(error))
        }
        show(outcome.message, isError: outcome.isError)
        return outcome
    }

    /// The request for the bot: the lemma, the contextual translation, the sentence and its translations.
    static func botWord(_ lookup: WordLookup, entry: VocabularyEntry, sentence: Sentence, sentenceTranslation: String?,
                        language: TranslationLanguage, book: LexiBook) -> BotWord {
        var translations = lookup.contextual.filter { !$0.value.isEmpty }
        if translations.isEmpty { translations = lookup.general.filter { !$0.value.isEmpty } }
        var sentenceTranslations = (entry.sentenceTranslations ?? [:]).filter { !$0.value.isEmpty }
        if let sentenceTranslation, !sentenceTranslation.isEmpty, sentenceTranslations[language.rawValue] == nil {
            sentenceTranslations[language.rawValue] = sentenceTranslation
        }
        return BotWord(english: lookup.lemma, translations: translations, sentence: sentence.en,
                       sentenceTranslations: sentenceTranslations.isEmpty ? nil : sentenceTranslations,
                       book: book.work.title(in: "en"), level: lookup.entry?.level ?? book.edition.cefr?.rawValue)
    }

    static func describeBotError(_ error: Error) -> String {
        switch error {
        case BotError.unauthorized: L("lexi-reader.bot.unauthorized")
        case BotError.forbidden, BotError.wrongUser: L("lexi-reader.bot.forbidden")
        case BotError.http(400, let message): L("lexi-reader.bot.rejected", message)
        default: L("lexi-reader.bot.failed", error.localizedDescription)
        }
    }

    private func record(_ reply: BotReply, for entryID: UUID?) -> BotSendOutcome {
        let status: VocabularyEntry.BotStatus = reply.status == "exists" ? .exists : .added
        if let entryID { setBotStatus(status, for: entryID, sentAt: Date()) }
        return status == .added ? .added(reply.english) : .exists(reply.english)
    }

    private func setBotStatus(_ status: VocabularyEntry.BotStatus, for id: UUID, sentAt: Date?) {
        vocabulary.update(id) {
            $0.botStatus = status
            if let sentAt { $0.botSentAt = sentAt }
        }
        words = vocabulary.all()
    }

    /// Delivers queued words one by one, oldest first; stops at the first connection problem.
    /// A word the bot rejects for good (bad key, wrong user) stays queued until the settings are fixed.
    func flushBotOutbox() async {
        guard !isFlushingOutbox, let client = settings.botClient else { return }
        let pending = outbox.all()
        guard !pending.isEmpty else { return }
        isFlushingOutbox = true
        defer {
            isFlushingOutbox = false
            queuedBotWords = outbox.count
        }
        var delivered = 0
        for item in pending {
            do {
                let reply = try await client.add(item.word)
                outbox.remove(item.id)
                _ = record(reply, for: item.entryID)
                delivered += 1
            } catch where BotError.isRetryable(error) {
                outbox.markAttempt(item.id)
                break
            } catch BotError.http(400, _) {
                // The bot will never accept this word: don't keep it forever.
                outbox.remove(item.id)
                if let entryID = item.entryID { vocabulary.update(entryID) { $0.botStatus = nil } }
                words = vocabulary.all()
            } catch {
                outbox.markAttempt(item.id)
                show(Self.describeBotError(error), isError: true)
                break
            }
        }
        if delivered > 0 { show(L("lexi-reader.bot.queueDelivered", delivered)) }
    }

    /// Retries the outbox when the device gets a connection back.
    private func watchNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.flushBotOutbox() }
        }
        monitor.start(queue: DispatchQueue(label: "LexiReader.NetworkMonitor"))
        pathMonitor = monitor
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
    /// `-lexiImport <path>` imports a file (path relative to the app home, e.g. `tmp/book.lexibook`),
    /// `-lexiOpenBook <id>` opens a book, `-lexiSelectWord <chapter.paragraph.sentence.offset>` taps a word,
    /// `-lexiShowPassage <chapter.paragraph.sentence>` long-presses a sentence,
    /// `-lexiBotURL <url> -lexiBotToken <key> -lexiBotTelegramID <id>` connect a local test bot.
    func applyDebugLaunchArguments() {
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: "lexiImport") {
            importFile(URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)))
        }
        if let id = defaults.string(forKey: "lexiOpenBook") { openBookID = id }
        if let theme = defaults.string(forKey: "lexiTheme"), let value = ReaderTheme(rawValue: theme) { settings.theme = value }
        if let url = defaults.string(forKey: "lexiBotURL") { settings.botURL = url }
        if let token = defaults.string(forKey: "lexiBotToken") { settings.botToken = token }
        if let id = defaults.string(forKey: "lexiBotTelegramID") { settings.botTelegramID = id }
    }

    static var debugWordSelection: (Int, Int, Int, Int)? {
        let parts = (UserDefaults.standard.string(forKey: "lexiSelectWord") ?? "").split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 ? (parts[0], parts[1], parts[2], parts[3]) : nil
    }

    static var debugPassage: (Int, Int, Int)? {
        let parts = (UserDefaults.standard.string(forKey: "lexiShowPassage") ?? "").split(separator: ".").compactMap { Int($0) }
        return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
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
