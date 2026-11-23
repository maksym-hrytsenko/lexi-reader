import Foundation
import Observation
import LexiReaderCore
import LexiReaderStorage

/// A tapped word: where it is and which sentence it belongs to.
struct WordSelection: Identifiable, Equatable {
    let id = UUID()
    var chapter: Int
    var paragraph: Int
    var sentence: Int
    var word: LocatedWord
}

/// A long-pressed sentence whose translation (or its paragraph's) is shown until hidden.
struct PassageSelection: Identifiable, Equatable {
    let id = UUID()
    var chapter: Int
    var paragraph: Int
    var sentence: Int
}

/// Reader state for one open book.
@MainActor
@Observable
final class ReaderModel {
    let book: LexiBook
    @ObservationIgnored let app: AppModel
    private(set) var chapterIndex: Int
    /// Paragraph at the top of the screen.
    private(set) var paragraphIndex: Int
    private(set) var state: ReadingState
    var selection: WordSelection?
    /// Translation on demand (long press); the page itself stays English-only.
    var passage: PassageSelection?
    /// A jump the text view must perform (token changes each time).
    private(set) var scrollRequest = ScrollRequest(paragraph: 0, highlight: nil, token: 0)
    var isAtChapterEnd = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    struct ScrollRequest: Equatable {
        var paragraph: Int
        var highlight: String?
        var token: Int
    }

    init(book: LexiBook, app: AppModel) {
        self.book = book
        self.app = app
        let state = app.reading.state(for: book.id)
        self.state = state
        chapterIndex = min(state.position.chapter, max(book.chapters.count - 1, 0))
        paragraphIndex = state.position.paragraph
        scrollRequest = ScrollRequest(paragraph: paragraphIndex, highlight: nil, token: 1)
        app.markOpened(book.id)
    }

    var chapter: Chapter { book.chapters[chapterIndex] }
    var hasTranslations: Bool { !book.edition.translations.isEmpty }
    var position: ReadingPosition { ReadingPosition(chapter: chapterIndex, paragraph: paragraphIndex) }
    var progress: Double { ProgressCalculator.progress(of: position, in: book) }

    func sentence(_ selection: WordSelection) -> Sentence {
        book.chapters[selection.chapter].paragraphs[selection.paragraph].sentences[selection.sentence]
    }

    func sentence(_ passage: PassageSelection) -> Sentence {
        paragraph(passage).sentences[passage.sentence]
    }

    func paragraph(_ passage: PassageSelection) -> Paragraph {
        book.chapters[passage.chapter].paragraphs[passage.paragraph]
    }

    // MARK: - Navigation

    func go(chapter: Int, paragraph: Int = 0, highlight: String? = nil) {
        guard book.chapters.indices.contains(chapter) else { return }
        chapterIndex = chapter
        paragraphIndex = paragraph
        passage = nil
        isAtChapterEnd = false
        scrollRequest = ScrollRequest(paragraph: paragraph, highlight: highlight, token: scrollRequest.token + 1)
        persist()
    }

    func nextChapter() { go(chapter: chapterIndex + 1) }
    func previousChapter() { go(chapter: chapterIndex - 1) }

    /// Called by the text view while scrolling.
    func visibleParagraphChanged(_ paragraph: Int) {
        guard paragraph != paragraphIndex else { return }
        paragraphIndex = paragraph
        persist()
    }

    private func persist() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    func flush() {
        state.position = position
        app.reading.save(state, for: book.id)
        app.updateProgress(book.id, progress: progress)
    }

    // MARK: - Bookmarks

    var currentBookmark: Bookmark? {
        state.bookmarks.first { $0.position == position }
    }

    func toggleBookmark() {
        if let existing = currentBookmark {
            state.bookmarks.removeAll { $0.id == existing.id }
        } else {
            let paragraph = chapter.paragraphs.indices.contains(paragraphIndex) ? chapter.paragraphs[paragraphIndex].text : ""
            state.bookmarks.append(Bookmark(position: position, chapterTitle: chapter.title(in: "en"),
                                            snippet: String(paragraph.prefix(140))))
        }
        app.reading.save(state, for: book.id)
    }

    func deleteBookmarks(_ ids: Set<UUID>) {
        state.bookmarks.removeAll { ids.contains($0.id) }
        app.reading.save(state, for: book.id)
    }

    // MARK: - Search

    struct SearchResult: Identifiable {
        let id = UUID()
        var chapter: Int
        var paragraph: Int
        var chapterTitle: String
        var snippet: String
    }

    func search(_ query: String) -> [SearchResult] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard needle.count >= 2 else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var results: [SearchResult] = []
        for (c, chapter) in book.chapters.enumerated() {
            for (p, paragraph) in chapter.paragraphs.enumerated() {
                let candidates = [paragraph.text, paragraph.translation(.uk) ?? "", paragraph.translation(.ru) ?? ""]
                guard let text = candidates.first(where: { $0.range(of: needle, options: options) != nil }),
                      let range = text.range(of: needle, options: options) else { continue }
                let start = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
                let snippet = (start > text.startIndex ? "…" : "") + text[start..<end] + (end < text.endIndex ? "…" : "")
                results.append(SearchResult(chapter: c, paragraph: p, chapterTitle: chapter.title(in: "en"), snippet: String(snippet)))
                if results.count >= 200 { return results }
            }
        }
        return results
    }
}
