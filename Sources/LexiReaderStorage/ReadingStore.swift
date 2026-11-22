import Foundation
import LexiReaderCore

/// A place in a book: chapter index and paragraph index inside it.
public struct ReadingPosition: Codable, Hashable, Sendable {
    public var chapter: Int
    public var paragraph: Int

    public init(chapter: Int, paragraph: Int) {
        self.chapter = chapter
        self.paragraph = paragraph
    }

    public static let start = ReadingPosition(chapter: 0, paragraph: 0)
}

public struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var position: ReadingPosition
    public var chapterTitle: String
    public var snippet: String
    public var createdAt: Date

    public init(position: ReadingPosition, chapterTitle: String, snippet: String, createdAt: Date = Date()) {
        id = UUID()
        self.position = position
        self.chapterTitle = chapterTitle
        self.snippet = snippet
        self.createdAt = createdAt
    }
}

public struct ReadingState: Codable, Hashable, Sendable {
    public var position: ReadingPosition = .start
    public var bookmarks: [Bookmark] = []
    public var updatedAt: Date?

    public init() {}
}

/// Per-book position and bookmarks: `state/<book id>.json`.
public final class ReadingStore: @unchecked Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory.appendingPathComponent("state")
    }

    private func url(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }

    public func state(for id: String) -> ReadingState {
        JSONFile.read(ReadingState.self, from: url(id)) ?? ReadingState()
    }

    public func save(_ state: ReadingState, for id: String) {
        var state = state
        state.updatedAt = Date()
        try? JSONFile.write(state, to: url(id))
    }

    public func delete(_ id: String) {
        try? FileManager.default.removeItem(at: url(id))
    }
}

/// Overall progress (0...1) of a position, weighted by words.
public enum ProgressCalculator {
    public static func progress(of position: ReadingPosition, in book: LexiBook) -> Double {
        let total = max(book.wordCount, 1)
        var before = 0
        for (index, chapter) in book.chapters.enumerated() {
            if index < position.chapter {
                before += chapter.wordCount
            } else if index == position.chapter {
                before += chapter.paragraphs.prefix(position.paragraph).reduce(0) { $0 + $1.wordCount }
                break
            }
        }
        return min(1, Double(before) / Double(total))
    }
}
