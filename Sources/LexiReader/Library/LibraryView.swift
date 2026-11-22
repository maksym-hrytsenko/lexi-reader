import SwiftUI
import LexiReaderCore
import LexiReaderStorage

struct LibraryView: View {
    let model: AppModel
    let showsExit: Bool
    @State private var showsImporter = false
    @State private var editionChoice: [BookItem]?
    @State private var prepareRequest: PrepareRequest?
    @State private var itemToDelete: BookItem?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if let job = model.preparation.job { PreparationBanner(service: model.preparation, job: job) }
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(model.works, id: \.first!.workID) { editions in
                        BookCard(editions: editions, language: model.settings.translationLanguage) { item in
                            model.openBookID = item.id
                        }
                        .contextMenu { menu(for: editions) }
                    }
                }
                .padding(16)
            }
            .overlay {
                if model.items.isEmpty {
                    ContentUnavailableView {
                        Label(L("lexi-reader.library.empty"), systemImage: "books.vertical")
                    } description: {
                        Text(L("lexi-reader.library.empty.hint"))
                    } actions: {
                        Button(L("lexi-reader.library.import")) { showsImporter = true }.buttonStyle(.borderedProminent)
                    }
                }
                if model.isImporting { ProgressView(L("lexi-reader.library.importing")).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            }
            .navigationTitle(L("lexi-reader.tab.library"))
            .toolbar {
                ExitButton(model: model, shows: showsExit)
                ToolbarItem(placement: .primaryAction) {
                    Button { showsImporter = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L("lexi-reader.library.import"))
                }
            }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: AppModel.importableTypes, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { urls.forEach(model.importFile) }
            }
            .sheet(item: Binding(get: { model.pendingSource.map(PendingSource.init) }, set: { if $0 == nil { model.pendingSource = nil } })) { pending in
                ForeignBookSheet(model: model, source: pending.source) { level in
                    model.pendingSource = nil
                    prepareRequest = PrepareRequest(source: pending.source, level: level)
                }
            }
            .sheet(item: $prepareRequest) { request in
                PrepareSheet(model: model, source: request.source, initialLevel: request.level)
            }
            .confirmationDialog(L("lexi-reader.library.delete.confirm"), isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }), titleVisibility: .visible) {
                Button(L("lexi-reader.delete"), role: .destructive) {
                    if let itemToDelete { model.delete(itemToDelete) }
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for editions: [BookItem]) -> some View {
        ForEach(editions) { item in
            Button { model.openBookID = item.id } label: {
                Label(L("lexi-reader.library.open", levelTitle(item.level)), systemImage: "book")
            }
        }
        if let original = editions.first(where: { $0.isOriginal && $0.originalLanguage == "en" }), let book = model.book(original.id) {
            Button {
                prepareRequest = PrepareRequest(source: SourceDocument(book: book), level: "B1")
            } label: {
                Label(L("lexi-reader.library.prepareAPI"), systemImage: "wand.and.stars")
            }
        }
        Divider()
        ForEach(editions) { item in
            Button(role: .destructive) { itemToDelete = item } label: {
                Label(L("lexi-reader.library.deleteEdition", levelTitle(item.level)), systemImage: "trash")
            }
        }
    }

    struct PendingSource: Identifiable {
        let source: SourceDocument
        var id: String { source.workID }
    }

    struct PrepareRequest: Identifiable {
        let source: SourceDocument
        let level: String
        var id: String { source.workID + level }
    }
}

func levelTitle(_ level: String) -> String {
    level == Edition.originalLevel ? L("lexi-reader.level.original") : level
}

/// A work with its editions (levels) as chips; the cover is generated from the title.
struct BookCard: View {
    let editions: [BookItem]
    let language: TranslationLanguage
    let open: (BookItem) -> Void

    private var main: BookItem {
        editions.max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) } ?? editions[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open(main) } label: { Cover(item: main) }
                .buttonStyle(.plain)
            Text(main.title(in: "en")).font(.subheadline.weight(.semibold)).lineLimit(2)
            if let translated = main.title[language.rawValue], translated != main.title(in: "en") {
                Text(translated).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if let author = main.author(in: "en") {
                Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(editions) { item in
                        Button { open(item) } label: {
                            HStack(spacing: 3) {
                                Text(levelTitle(item.level))
                                if item.glossed { Image(systemName: "character.book.closed.fill").font(.system(size: 8)) }
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(item.id == main.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Capsule())
                            .foregroundStyle(item.id == main.id ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if main.progress > 0 {
                ProgressView(value: main.progress).tint(.accentColor)
            }
        }
    }
}

struct Cover: View {
    let item: BookItem

    private var palette: [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.15, green: 0.20, blue: 0.43), Color(red: 0.06, green: 0.43, blue: 0.45)],
            [Color(red: 0.45, green: 0.16, blue: 0.20), Color(red: 0.80, green: 0.45, blue: 0.20)],
            [Color(red: 0.12, green: 0.35, blue: 0.22), Color(red: 0.55, green: 0.68, blue: 0.30)],
            [Color(red: 0.30, green: 0.18, blue: 0.45), Color(red: 0.75, green: 0.40, blue: 0.62)],
            [Color(red: 0.20, green: 0.22, blue: 0.25), Color(red: 0.50, green: 0.55, blue: 0.62)],
        ]
        let index = Int(StableHash.hex(item.workID).suffix(4), radix: 16).map { $0 % palettes.count } ?? 0
        return palettes[index]
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title(in: "en"))
                    .font(.system(.headline, design: .serif).weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(4)
                if let author = item.author(in: "en") {
                    Text(author).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                }
            }
            .padding(12)
            Rectangle().fill(Color(red: 1, green: 0.71, blue: 0.23)).frame(width: 34, height: 5)
                .offset(x: 12, y: -6)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 14)
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
    }
}

/// Shows the progress of an in-app API preparation.
struct PreparationBanner: View {
    let service: PreparationService
    let job: PreparationService.Job

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("lexi-reader.prepare.banner", job.title, job.level)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                switch job.state {
                case .running: Button(L("lexi-reader.prepare.stop")) { service.cancel() }.font(.caption)
                default: Button { service.dismiss() } label: { Image(systemName: "xmark") }.font(.caption)
                }
            }
            ProgressView(value: Double(job.done), total: Double(max(job.total, 1)))
            HStack {
                Text(L("lexi-reader.prepare.progress", job.done, job.total))
                Spacer()
                Text(String(format: "$%.2f", job.spent))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if case .failed(let message) = job.state {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .padding([.horizontal, .top], 16)
    }
}
