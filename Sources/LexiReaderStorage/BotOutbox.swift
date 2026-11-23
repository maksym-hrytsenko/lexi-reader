import Foundation
import LexiReaderCore

/// A word that could not reach the bot (no connection, server down) and waits to be sent.
public struct QueuedBotWord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The saved word in `vocabulary.json` whose bot status is updated once it is delivered.
    public var entryID: UUID?
    public var word: BotWord
    public var queuedAt: Date
    public var attempts: Int

    public init(entryID: UUID?, word: BotWord, queuedAt: Date = Date()) {
        id = UUID()
        self.entryID = entryID
        self.word = word
        self.queuedAt = queuedAt
        attempts = 0
    }

    /// The same word from the same sentence of the same book is queued once.
    func isSame(as other: QueuedBotWord) -> Bool {
        word.english.lowercased() == other.word.english.lowercased()
            && word.sentence == other.word.sentence && word.book == other.word.book
    }
}

/// `bot-outbox.json`: words the user pressed "To Telegram" for while offline, oldest first.
/// Only words the user sent by hand get here; the app delivers them one by one later.
public final class BotOutbox: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(directory: URL) {
        url = directory.appendingPathComponent("bot-outbox.json")
    }

    public func all() -> [QueuedBotWord] {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    public var count: Int { all().count }

    /// Adds a word; a repeated press for the same word and sentence replaces the queued one.
    @discardableResult
    public func enqueue(_ item: QueuedBotWord) -> QueuedBotWord {
        lock.lock(); defer { lock.unlock() }
        var items = read()
        var stored = item
        if let index = items.firstIndex(where: { $0.isSame(as: item) }) {
            stored.id = items[index].id
            stored.queuedAt = items[index].queuedAt
            stored.attempts = items[index].attempts
            items[index] = stored
        } else {
            items.append(stored)
        }
        write(items)
        return stored
    }

    public func remove(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        write(read().filter { $0.id != id })
    }

    public func markAttempt(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        var items = read()
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].attempts += 1
        write(items)
    }

    private func read() -> [QueuedBotWord] {
        (JSONFile.read([QueuedBotWord].self, from: url) ?? []).sorted { $0.queuedAt < $1.queuedAt }
    }

    private func write(_ items: [QueuedBotWord]) {
        if items.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? JSONFile.write(items, to: url)
        }
    }
}
