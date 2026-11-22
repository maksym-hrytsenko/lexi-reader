import SwiftUI
import LexiReaderCore
import LexiReaderStorage

/// Loads the book, then shows the reader (full screen over the library).
struct ReaderContainer: View {
    let model: AppModel
    let bookID: String
    @State private var reader: ReaderModel?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let reader {
                ReaderView(reader: reader, settings: model.settings)
            } else if failed {
                ContentUnavailableView {
                    Label(L("lexi-reader.reader.missing"), systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(L("lexi-reader.close")) { dismiss() }
                }
            } else {
                ProgressView()
            }
        }
        .task {
            guard reader == nil else { return }
            if let book = model.book(bookID) { reader = ReaderModel(book: book, app: model) } else { failed = true }
        }
    }
}

struct ReaderView: View {
    @Bindable var reader: ReaderModel
    @Bindable var settings: SettingsModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var sheet: Sheet?

    enum Sheet: String, Identifiable {
        case contents, search, bookmarks, appearance
        var id: String { rawValue }
    }

    private var colors: ThemeColors { ThemeColors.make(settings.theme, custom: settings.customBackground) }

    private var showTranslations: Bool {
        reader.hasTranslations && settings.layout == .paragraph
    }

    private var options: RenderOptions {
        RenderOptions(font: settings.font, fontSize: settings.fontSize, lineSpacing: settings.lineSpacing,
                      paragraphSpacing: settings.paragraphSpacing, layout: settings.layout,
                      language: settings.translationLanguage, translationScale: settings.translationScale,
                      justify: settings.justify, markSaved: settings.markSavedWords, theme: settings.theme,
                      customBackground: settings.customBackground,
                      savedForms: settings.markSavedWords ? Set(reader.app.words.flatMap { [$0.lemma.lowercased(), $0.surface.lowercased()] }) : [])
    }

    var body: some View {
        ZStack {
            Color(colors.background).ignoresSafeArea()
            ChapterTextView(reader: reader, options: options, showTranslations: showTranslations,
                            horizontalInset: settings.margins, topInset: 12, bottomInset: 12)
                .ignoresSafeArea(edges: .bottom)
        }
        .background(TranslationHost(translator: reader.app.translator))
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .environment(\.colorScheme, settings.theme == .system ? colorScheme : (colors.isDark(in: .current) ? .dark : .light))
        .sheet(item: $reader.selection) { selection in
            WordCardView(app: reader.app, reader: reader, selection: selection)
                .presentationDetents([.height(330), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .height(330)))
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .contents: ContentsSheet(reader: reader, language: settings.translationLanguage)
            case .search: SearchSheet(reader: reader)
            case .bookmarks: BookmarksSheet(reader: reader)
            case .appearance:
                AppearanceSheet(settings: settings, hasTranslations: reader.hasTranslations)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
        .onDisappear { reader.flush() }
        #if DEBUG
        .task {
            guard let (c, p, s, offset) = AppModel.debugWordSelection, reader.selection == nil,
                  reader.book.chapters.indices.contains(c) else { return }
            try? await Task.sleep(for: .seconds(1))
            let sentence = reader.book.chapters[c].paragraphs[p].sentences[s]
            if let word = WordLocator.word(in: sentence.en, at: offset) {
                reader.selection = WordSelection(chapter: c, paragraph: p, sentence: s, word: word)
            }
        }
        #endif
        .statusBarHidden(false)
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { reader.flush(); dismiss() } label: { Image(systemName: "xmark") }
                .accessibilityLabel(L("lexi-reader.close"))
            VStack(spacing: 1) {
                Text(reader.book.work.title(in: "en")).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(reader.chapter.title(in: "en")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            if reader.hasTranslations {
                Button {
                    settings.layout = settings.layout == .paragraph ? .off : .paragraph
                } label: {
                    Image(systemName: settings.layout == .paragraph ? "text.bubble.fill" : "text.bubble")
                }
                .accessibilityLabel(L("lexi-reader.reader.toggleTranslation"))
            }
            Menu {
                Button { sheet = .contents } label: { Label(L("lexi-reader.reader.contents"), systemImage: "list.bullet") }
                Button { sheet = .search } label: { Label(L("lexi-reader.reader.search"), systemImage: "magnifyingglass") }
                Button { sheet = .bookmarks } label: { Label(L("lexi-reader.reader.bookmarks"), systemImage: "bookmark") }
                Button { reader.toggleBookmark() } label: {
                    Label(reader.currentBookmark == nil ? L("lexi-reader.reader.addBookmark") : L("lexi-reader.reader.removeBookmark"),
                          systemImage: reader.currentBookmark == nil ? "bookmark.fill" : "bookmark.slash")
                }
            } label: { Image(systemName: "ellipsis.circle") }
            Button { sheet = .appearance } label: { Image(systemName: "textformat.size") }
                .accessibilityLabel(L("lexi-reader.reader.appearance"))
        }
        .font(.body)
        .foregroundStyle(Color(colors.text))
        .tint(Color(colors.text))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(colors.background).opacity(0.96))
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if reader.isAtChapterEnd && reader.chapterIndex + 1 < reader.book.chapters.count {
                Button {
                    reader.nextChapter()
                } label: {
                    Label(L("lexi-reader.reader.nextChapter"), systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(Color(colors.accent))
            }
            HStack(spacing: 12) {
                Button { reader.previousChapter() } label: { Image(systemName: "chevron.left") }
                    .disabled(reader.chapterIndex == 0)
                VStack(spacing: 4) {
                    ProgressView(value: reader.progress)
                        .tint(Color(colors.accent))
                    Text(L("lexi-reader.reader.progress", reader.chapterIndex + 1, reader.book.chapters.count, Int((reader.progress * 100).rounded())))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color(colors.secondary))
                }
                Button { reader.nextChapter() } label: { Image(systemName: "chevron.right") }
                    .disabled(reader.chapterIndex + 1 >= reader.book.chapters.count)
            }
            .foregroundStyle(Color(colors.text))
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(Color(colors.background).opacity(0.96))
    }
}

// MARK: - Sheets

struct ContentsSheet: View {
    let reader: ReaderModel
    let language: TranslationLanguage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Array(reader.book.chapters.enumerated()), id: \.offset) { index, chapter in
                Button {
                    reader.go(chapter: index)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chapter.title(in: "en")).foregroundStyle(.primary)
                            if let translated = chapter.title[language.rawValue], translated != chapter.title(in: "en") {
                                Text(translated).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if index == reader.chapterIndex { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
            }
            .navigationTitle(L("lexi-reader.reader.contents"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("lexi-reader.done")) { dismiss() } } }
        }
    }
}

struct SearchSheet: View {
    let reader: ReaderModel
    @State private var query = ""
    @State private var results: [ReaderModel.SearchResult] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(results) { result in
                Button {
                    reader.go(chapter: result.chapter, paragraph: result.paragraph, highlight: query)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.chapterTitle).font(.caption).foregroundStyle(.secondary)
                        Text(result.snippet).foregroundStyle(.primary).lineLimit(3)
                    }
                }
            }
            .overlay {
                if query.count >= 2 && results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("lexi-reader.reader.searchPrompt"))
            .onChange(of: query) { results = reader.search(query) }
            .navigationTitle(L("lexi-reader.reader.search"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("lexi-reader.done")) { dismiss() } } }
        }
    }
}

struct BookmarksSheet: View {
    let reader: ReaderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(reader.state.bookmarks.sorted { ($0.position.chapter, $0.position.paragraph) < ($1.position.chapter, $1.position.paragraph) }) { bookmark in
                    Button {
                        reader.go(chapter: bookmark.position.chapter, paragraph: bookmark.position.paragraph)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bookmark.chapterTitle).font(.caption).foregroundStyle(.secondary)
                            Text(bookmark.snippet).foregroundStyle(.primary).lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { reader.deleteBookmarks([bookmark.id]) } label: { Label(L("lexi-reader.delete"), systemImage: "trash") }
                    }
                }
            }
            .overlay {
                if reader.state.bookmarks.isEmpty {
                    ContentUnavailableView(L("lexi-reader.reader.noBookmarks"), systemImage: "bookmark",
                                           description: Text(L("lexi-reader.reader.noBookmarks.hint")))
                }
            }
            .navigationTitle(L("lexi-reader.reader.bookmarks"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("lexi-reader.done")) { dismiss() } } }
        }
    }
}

struct AppearanceSheet: View {
    @Bindable var settings: SettingsModel
    let hasTranslations: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(L("lexi-reader.appearance.text")) {
                    Picker(L("lexi-reader.appearance.font"), selection: $settings.font) {
                        ForEach(ReaderFont.allCases) { font in
                            Text(font.title).font(Font(font.uiFont(size: 17))).tag(font)
                        }
                    }
                    slider(L("lexi-reader.appearance.size"), value: $settings.fontSize, range: 13...34, step: 1, format: "%.0f")
                    slider(L("lexi-reader.appearance.lineSpacing"), value: $settings.lineSpacing, range: 1.0...2.2, step: 0.05, format: "%.2f")
                    slider(L("lexi-reader.appearance.paragraphSpacing"), value: $settings.paragraphSpacing, range: 0...2, step: 0.1, format: "%.1f")
                    slider(L("lexi-reader.appearance.margins"), value: $settings.margins, range: 8...48, step: 2, format: "%.0f")
                    Toggle(L("lexi-reader.appearance.justify"), isOn: $settings.justify)
                }
                Section(L("lexi-reader.appearance.theme")) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(ReaderTheme.allCases) { theme in themeSwatch(theme) }
                        }
                        .padding(.vertical, 4)
                    }
                    if settings.theme == .custom {
                        ColorPicker(L("lexi-reader.appearance.background"), selection: Binding(
                            get: { Color(UIColor(hex: settings.customBackground)) },
                            set: { settings.customBackground = UIColor($0).hexString }), supportsOpacity: false)
                    }
                }
                if hasTranslations {
                    Section(L("lexi-reader.appearance.translation")) {
                        Picker(L("lexi-reader.appearance.layout"), selection: $settings.layout) {
                            Text(L("lexi-reader.layout.off")).tag(TranslationLayout.off)
                            Text(L("lexi-reader.layout.paragraph")).tag(TranslationLayout.paragraph)
                        }
                        .pickerStyle(.segmented)
                        slider(L("lexi-reader.appearance.translationSize"), value: $settings.translationScale, range: 0.6...1.0, step: 0.05, format: "%.2f")
                    }
                }
                Section {
                    Picker(L("lexi-reader.settings.translationLanguage"), selection: $settings.translationLanguage) {
                        Text(L("lexi-reader.language.uk")).tag(TranslationLanguage.uk)
                        Text(L("lexi-reader.language.ru")).tag(TranslationLanguage.ru)
                    }
                    Toggle(L("lexi-reader.appearance.markSaved"), isOn: $settings.markSavedWords)
                }
            }
            .navigationTitle(L("lexi-reader.reader.appearance"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("lexi-reader.done")) { dismiss() } } }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func themeSwatch(_ theme: ReaderTheme) -> some View {
        let colors = ThemeColors.make(theme, custom: settings.customBackground)
        return Button {
            settings.theme = theme
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color(colors.background))
                    Text("Aa").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(colors.text))
                }
                .frame(width: 44, height: 44)
                .overlay(Circle().stroke(settings.theme == theme ? Color.accentColor : Color.secondary.opacity(0.3),
                                         lineWidth: settings.theme == theme ? 3 : 1))
                Text(L("lexi-reader.theme.\(theme.rawValue)")).font(.caption2).foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
    }
}
