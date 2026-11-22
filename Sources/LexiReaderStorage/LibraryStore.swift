import Foundation
import LexiReaderCore

/// What the library list shows for one edition (the book text lives in its own file).
public struct BookItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var workID: String
    public var title: [String: String]
    public var author: [String: String]?
    public var originalLanguage: String
    public var level: String
    public var translations: [String]
    public var glossed: Bool
    public var wordCount: Int
    public var chapterCount: Int
    public var addedAt: Date
    public var lastOpenedAt: Date?
    /// 0...1
    public var progress: Double

    public init(book: LexiBook, addedAt: Date = Date()) {
        id = book.id
        workID = book.work.id
        title = book.work.title
        author = book.work.author
        originalLanguage = book.work.originalLanguage
        level = book.edition.level
        translations = book.edition.translations
        glossed = book.edition.glossed
        wordCount = book.wordCount
        chapterCount = book.chapters.count
        self.addedAt = addedAt
        progress = 0
    }

    public func title(in language: String) -> String {
        title[language] ?? title["en"] ?? title.values.first ?? id
    }

    public func author(in language: String) -> String? {
        guard let author else { return nil }
        return author[language] ?? author["en"] ?? author.values.first
    }

    public var isOriginal: Bool { level == Edition.originalLevel }
}

/// Books on disk: `library.json` (the list) and `books/<id>.lexibook` (contents).
public final class LibraryStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    private var cachedBook: LexiBook?

    public init(directory: URL) {
        self.directory = directory
    }

    private var indexURL: URL { directory.appendingPathComponent("library.json") }
    private func bookURL(_ id: String) -> URL { directory.appendingPathComponent("books/\(id).\(LexiBook.fileExtension)") }

    public func items() -> [BookItem] {
        JSONFile.read([BookItem].self, from: indexURL) ?? []
    }

    /// Adds or replaces an edition. Returns the saved item.
    @discardableResult
    public func add(_ book: LexiBook) throws -> BookItem {
        lock.lock(); defer { lock.unlock() }
        try JSONFile.write(book, to: bookURL(book.id), compact: true)
        var items = items()
        var item = BookItem(book: book)
        if let old = items.first(where: { $0.id == book.id }) {
            item.addedAt = old.addedAt
            item.progress = old.progress
            item.lastOpenedAt = old.lastOpenedAt
        }
        items.removeAll { $0.id == book.id }
        items.append(item)
        try JSONFile.write(items, to: indexURL)
        if cachedBook?.id == book.id { cachedBook = book }
        return item
    }

    public func book(_ id: String) throws -> LexiBook {
        lock.lock(); defer { lock.unlock() }
        if let cachedBook, cachedBook.id == id { return cachedBook }
        let book = try LexiBookCodec.decode(Data(contentsOf: bookURL(id)))
        cachedBook = book
        return book
    }

    public func fileURL(of id: String) -> URL { bookURL(id) }

    public func delete(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: bookURL(id))
        try JSONFile.write(items().filter { $0.id != id }, to: indexURL)
        if cachedBook?.id == id { cachedBook = nil }
    }

    public func update(_ id: String, _ change: (inout BookItem) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var items = items()
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        try? JSONFile.write(items, to: indexURL)
    }
}

public enum JSONFile {
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    public static func write<T: Encodable>(_ value: T, to url: URL, compact: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = compact ? [.sortedKeys, .withoutEscapingSlashes] : [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
