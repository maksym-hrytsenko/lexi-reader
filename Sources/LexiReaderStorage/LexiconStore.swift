import Foundation
import LexiReaderCore

/// The user's growing offline dictionary and the cache of live lookups (one SQLite file).
///
/// - `lexicon`: entries from every imported prepared book and from API "More" answers,
///   keyed "lemma|pos" with a lemma index, so a word met in a plain book can be
///   translated offline once it appeared in any prepared book.
/// - `cache`: answers of the on-device translator and the API (word in sentence,
///   sentence translations), so nothing is paid for twice.
public final class LexiconStore: @unchecked Sendable {
    private let db: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL) throws {
        db = try SQLiteDatabase(url: url)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS lexicon (
                key TEXT PRIMARY KEY,
                lemma TEXT NOT NULL,
                json TEXT NOT NULL,
                source TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_lexicon_lemma ON lexicon(lemma);
            CREATE TABLE IF NOT EXISTS cache (
                key TEXT PRIMARY KEY,
                json TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            """)
    }

    /// Adds entries; existing keys are kept unless `overwrite` (an API answer refines a book entry).
    public func add(_ entries: [LexiconEntry], source: String, overwrite: Bool = false) throws {
        let now = Date().timeIntervalSince1970
        let verb = overwrite ? "INSERT OR REPLACE" : "INSERT OR IGNORE"
        try db.transaction { run in
            for entry in entries {
                guard let json = try? String(decoding: encoder.encode(entry), as: UTF8.self) else { continue }
                try run("\(verb) INTO lexicon (key, lemma, json, source, updated_at) VALUES (?, ?, ?, ?, ?)",
                        [entry.key, entry.lemma.lowercased(), json, source, now])
            }
        }
    }

    public func entry(key: String) -> LexiconEntry? {
        guard let json = (try? db.query("SELECT json FROM lexicon WHERE key = ?", [key.lowercased()]))?.first?.first ?? nil else { return nil }
        return try? decoder.decode(LexiconEntry.self, from: Data(json.utf8))
    }

    /// Entries of a lemma (all parts of speech), the matching `pos` first.
    public func entries(lemma: String, pos: String? = nil) -> [LexiconEntry] {
        let rows = (try? db.query("SELECT json FROM lexicon WHERE lemma = ?", [lemma.lowercased()])) ?? []
        let entries = rows.compactMap { $0.first ?? nil }.compactMap { try? decoder.decode(LexiconEntry.self, from: Data($0.utf8)) }
        guard let pos else { return entries }
        return entries.sorted { ($0.pos == pos ? 0 : 1) < ($1.pos == pos ? 0 : 1) }
    }

    public var entryCount: Int {
        Int((try? db.query("SELECT COUNT(*) FROM lexicon"))?.first?.first??.description ?? "0") ?? 0
    }

    // MARK: - Cache

    public func cached<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let json = (try? db.query("SELECT json FROM cache WHERE key = ?", [key]))?.first?.first ?? nil else { return nil }
        return try? decoder.decode(T.self, from: Data(json.utf8))
    }

    public func cache<T: Encodable>(_ value: T, key: String) {
        guard let data = try? encoder.encode(value) else { return }
        _ = try? db.query("INSERT OR REPLACE INTO cache (key, json, created_at) VALUES (?, ?, ?)",
                          [key, String(decoding: data, as: UTF8.self), Date().timeIntervalSince1970])
    }

    public var cacheCount: Int {
        Int((try? db.query("SELECT COUNT(*) FROM cache"))?.first?.first??.description ?? "0") ?? 0
    }

    public func clearCache() throws {
        try db.execute("DELETE FROM cache")
    }

    /// Stable cache keys.
    public static func key(_ parts: String...) -> String {
        parts.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "|")
    }
}
