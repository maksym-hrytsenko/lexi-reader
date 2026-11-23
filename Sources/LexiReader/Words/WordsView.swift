import SwiftUI
import LexiReaderCore
import LexiReaderStorage

/// Saved words: search, status, export. A word goes to the bot only when its button is pressed.
struct WordsView: View {
    let model: AppModel
    let showsExit: Bool
    @State private var query = ""
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all, new, learned, sent
        var id: String { rawValue }
    }

    private var language: TranslationLanguage { model.settings.translationLanguage }

    private var filtered: [VocabularyEntry] {
        model.words.filter { entry in
            let matchesFilter: Bool = switch filter {
            case .all: true
            case .new: entry.status != .learned
            case .learned: entry.status == .learned
            case .sent: entry.botStatus == .added || entry.botStatus == .exists
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            return entry.lemma.localizedCaseInsensitiveContains(query) || entry.surface.localizedCaseInsensitiveContains(query)
                || entry.translation(language).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker(L("lexi-reader.words.filter"), selection: $filter) {
                    ForEach(Filter.allCases) { Text(L("lexi-reader.words.filter.\($0.rawValue)")).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                ForEach(filtered) { entry in
                    WordRow(entry: entry, language: language)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { model.deleteWords([entry.id]) } label: { Label(L("lexi-reader.delete"), systemImage: "trash") }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                model.setStatus(entry.status == .learned ? .new : .learned, for: entry.id)
                            } label: {
                                Label(entry.status == .learned ? L("lexi-reader.words.unlearn") : L("lexi-reader.words.learned"),
                                      systemImage: entry.status == .learned ? "arrow.uturn.backward" : "checkmark")
                            }
                            .tint(.green)
                        }
                        .contextMenu {
                            if entry.botStatus == nil || entry.botStatus == .queued {
                                Button { Task { await send(entry) } } label: { Label(L("lexi-reader.card.toBot"), systemImage: "paperplane") }
                            }
                            Button { Speech.shared.speak(entry.lemma) } label: { Label(L("lexi-reader.card.speak"), systemImage: "speaker.wave.2") }
                        }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.words.isEmpty {
                    ContentUnavailableView(L("lexi-reader.words.empty"), systemImage: "character.book.closed",
                                           description: Text(L("lexi-reader.words.empty.hint")))
                }
            }
            .searchable(text: $query, prompt: L("lexi-reader.words.search"))
            .navigationTitle(L("lexi-reader.tab.words"))
            .toolbar {
                ExitButton(model: model, shows: showsExit)
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if let csv = exportFile(csv: true) {
                            ShareLink(item: csv) { Label(L("lexi-reader.words.exportCSV"), systemImage: "tablecells") }
                        }
                        if let json = exportFile(csv: false) {
                            ShareLink(item: json) { Label(L("lexi-reader.words.exportJSON"), systemImage: "curlybraces") }
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(model.words.isEmpty)
                }
            }
        }
    }

    /// Words are only re-sent from here when they were never sent (the bot deduplicates anyway).
    private func send(_ entry: VocabularyEntry) async {
        let lookup = WordLookup(surface: entry.surface, lemma: entry.lemma, pos: entry.pos,
                                contextual: entry.translations, general: entry.general ?? [:], source: .lexicon)
        let sentence = Sentence(en: entry.sentence, uk: entry.sentenceTranslations?["uk"], ru: entry.sentenceTranslations?["ru"])
        guard let book = model.book(entry.bookID) else {
            model.show(L("lexi-reader.reader.missing"), isError: true)
            return
        }
        await model.sendToBot(lookup, sentence: sentence, sentenceTranslation: nil, book: book)
    }

    private func exportFile(csv: Bool) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(csv ? "lexi-words.csv" : "lexi-words.json")
        do {
            if csv {
                try VocabularyExporter.csv(model.words, language: language).write(to: url, atomically: true, encoding: .utf8)
            } else {
                try VocabularyExporter.json(model.words).write(to: url, options: .atomic)
            }
            return url
        } catch {
            return nil
        }
    }
}

struct WordRow: View {
    let entry: VocabularyEntry
    let language: TranslationLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.lemma).font(.headline)
                if let pos = entry.pos { Text(pos).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if entry.status == .learned { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if entry.botStatus == .queued {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(L("lexi-reader.words.queued"))
                } else if let bot = entry.botStatus {
                    Image(systemName: bot == .added ? "paperplane.fill" : "paperplane")
                        .foregroundStyle(.tint)
                        .accessibilityLabel(L("lexi-reader.words.inBot"))
                }
            }
            Text(entry.translation(language)).font(.subheadline)
            Text(entry.sentence).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Text(entry.bookTitle).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}
