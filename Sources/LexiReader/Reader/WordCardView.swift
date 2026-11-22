import SwiftUI
import AVFoundation
import LexiReaderCore
import LexiReaderStorage

/// Card shown when a word is tapped: the instant translation first, "More" on demand.
struct WordCardView: View {
    let app: AppModel
    let reader: ReaderModel
    let selection: WordSelection

    @State private var lookup: WordLookup?
    @State private var refining = false
    @State private var expanded = false
    @State private var details: WordDetails?
    @State private var loadingDetails = false
    @State private var detailsError: String?
    @State private var sentenceTranslation: String?
    @State private var sendingToBot = false
    @State private var showsDictionary = false

    private var language: TranslationLanguage { app.settings.translationLanguage }
    private var sentence: Sentence { reader.sentence(selection) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                translationBlock
                actions
                sentenceBlock
                if expanded { detailsBlock }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 30)
        }
        .task(id: selection.id) { await load() }
        .sheet(isPresented: $showsDictionary) {
            if let lookup { SystemDictionaryView(term: lookup.lemma).ignoresSafeArea() }
        }
    }

    // MARK: - Parts

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(lookup?.surface ?? selection.word.text)
                    .font(.title.weight(.semibold))
                HStack(spacing: 6) {
                    if let lookup, lookup.lemma.lowercased() != lookup.surface.lowercased() {
                        Text(lookup.lemma).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let pos = lookup?.pos { Chip(text: L("lexi-reader.pos.\(pos.replacingOccurrences(of: " ", with: "-"))"), fallback: pos) }
                    if let level = lookup?.entry?.level { Chip(text: level) }
                }
            }
            Spacer()
            Button { Speech.shared.speak(lookup?.surface ?? selection.word.text) } label: {
                Image(systemName: "speaker.wave.2.fill").font(.title3)
            }
            .accessibilityLabel(L("lexi-reader.card.speak"))
        }
    }

    @ViewBuilder
    private var translationBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lookup, let primary = lookup.primary(language) {
                Text(primary).font(.title3.weight(.medium))
                if let general = lookup.general[language.rawValue], !general.isEmpty,
                   lookup.contextual[language.rawValue]?.isEmpty == false, general != primary {
                    Text(general).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(sourceHint(lookup.source)).font(.caption2).foregroundStyle(.tertiary)
            } else if refining || lookup == nil {
                HStack(spacing: 8) { ProgressView(); Text(L("lexi-reader.card.translating")).foregroundStyle(.secondary) }
            } else {
                Text(L("lexi-reader.card.noTranslation")).foregroundStyle(.secondary)
            }
            if refining, lookup?.primary(language) != nil {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            let saved = lookup.map { app.isSaved(lemma: $0.lemma, bookID: reader.book.id) } ?? false
            Button {
                guard let lookup else { return }
                _ = app.save(lookup, sentence: sentence, book: reader.book)
                app.show(L("lexi-reader.card.saved"))
            } label: {
                Label(saved ? L("lexi-reader.card.savedShort") : L("lexi-reader.card.save"), systemImage: saved ? "star.fill" : "star")
            }
            .buttonStyle(.bordered)
            .disabled(lookup == nil)

            Button {
                guard let lookup else { return }
                sendingToBot = true
                Task {
                    await app.sendToBot(lookup, sentence: sentence, sentenceTranslation: sentenceTranslation, book: reader.book)
                    sendingToBot = false
                }
            } label: {
                if sendingToBot { ProgressView() } else { Label(L("lexi-reader.card.toBot"), systemImage: "paperplane") }
            }
            .buttonStyle(.bordered)
            .disabled(lookup == nil || sendingToBot || !app.settings.isBotConnected)

            Button {
                withAnimation { expanded.toggle() }
                if expanded { Task { await loadDetails() } }
            } label: {
                Label(L("lexi-reader.card.more"), systemImage: expanded ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.borderedProminent)
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .font(.footnote.weight(.medium))
        .controlSize(.regular)
    }

    private var sentenceBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(highlightedSentence).font(.callout)
            if let sentenceTranslation {
                Text(sentenceTranslation).font(.callout).foregroundStyle(.secondary)
            } else {
                Button(L("lexi-reader.card.translateSentence")) {
                    Task { sentenceTranslation = await app.lookup?.sentenceTranslation(sentence) }
                }
                .font(.caption)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private var highlightedSentence: AttributedString {
        var text = AttributedString(sentence.en)
        if let range = Range(selection.word.range, in: sentence.en),
           let lower = AttributedString.Index(range.lowerBound, within: text),
           let upper = AttributedString.Index(range.upperBound, within: text) {
            text[lower..<upper].font = .callout.weight(.bold)
            text[lower..<upper].foregroundColor = .accentColor
        }
        return text
    }

    @ViewBuilder
    private var detailsBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            if loadingDetails {
                HStack { ProgressView(); Text(L("lexi-reader.card.loadingDetails")).foregroundStyle(.secondary) }
            }
            if let details {
                if let explanation = details.explanation?.value(language), !explanation.isEmpty {
                    section(L("lexi-reader.card.inThisSentence")) { Text(explanation) }
                } else if let context = details.context?.value(language), !context.isEmpty {
                    section(L("lexi-reader.card.inThisSentence")) { Text(context) }
                }
                if let general = details.general?.value(language), !general.isEmpty {
                    section(L("lexi-reader.card.meanings")) { Text(general) }
                }
                if let senses = details.senses, !senses.isEmpty {
                    section(L("lexi-reader.card.senses")) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(senses.enumerated()), id: \.offset) { index, sense in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(index + 1). \(sense.translation(language))").font(.callout.weight(.medium))
                                    Text(sense.en).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let forms = details.forms, !forms.isEmpty {
                    section(L("lexi-reader.card.forms")) { Text(([details.lemma] + forms).joined(separator: " · ")) }
                }
                if let examples = details.examples, !examples.isEmpty {
                    section(L("lexi-reader.card.examples")) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(examples, id: \.self) { Text("• " + $0).font(.callout) }
                        }
                    }
                }
            }
            if let detailsError {
                Text(detailsError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                if app.lookup?.canUseAPI == true, details?.explanation == nil, !loadingDetails {
                    Button(L("lexi-reader.card.askAI")) { Task { await loadDetails(forceAPI: true) } }
                        .buttonStyle(.bordered)
                }
                Button(L("lexi-reader.card.systemDictionary")) { showsDictionary = true }
                    .buttonStyle(.bordered)
            }
            .font(.caption)
            if details == nil, !loadingDetails, app.lookup?.canUseAPI != true {
                Text(L("lexi-reader.card.noAPIHint")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func sourceHint(_ source: LookupSource) -> String {
        L("lexi-reader.source.\(source.rawValue)")
    }

    // MARK: - Loading

    private func load() async {
        guard let service = app.lookup else { return }
        expanded = false
        details = nil
        detailsError = nil
        let instant = service.instant(word: selection.word, sentence: sentence, book: reader.book)
        lookup = instant
        sentenceTranslation = sentence.translation(language)
        if instant.contextual[language.rawValue]?.isEmpty ?? true {
            refining = true
            lookup = await service.refine(instant, sentence: sentence)
            refining = false
        }
    }

    private func loadDetails(forceAPI: Bool = false) async {
        guard let service = app.lookup, let lookup else { return }
        detailsError = nil
        if !forceAPI, let offline = service.offlineDetails(for: lookup, sentence: sentence) {
            details = offline
            return
        }
        if service.canUseAPI {
            loadingDetails = true
            defer { loadingDetails = false }
            do {
                details = try await service.apiDetails(for: lookup, sentence: sentence)
                if let context = details?.sentence?.value(language), sentenceTranslation == nil { sentenceTranslation = context }
            } catch {
                detailsError = error.localizedDescription
            }
        } else {
            details = WordDetails(lemma: lookup.lemma, pos: lookup.pos,
                                  context: lookup.contextual[language.rawValue].map { WordDetails.Pair(uk: $0, ru: $0) },
                                  general: lookup.general.isEmpty ? nil : WordDetails.Pair(uk: lookup.general["uk"] ?? "", ru: lookup.general["ru"] ?? ""))
            if sentenceTranslation == nil { sentenceTranslation = await service.sentenceTranslation(sentence) }
        }
    }
}

struct Chip: View {
    let text: String

    init(text: String, fallback: String? = nil) {
        self.text = text.hasPrefix("lexi-reader.") ? (fallback ?? text) : text
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.tint.opacity(0.14), in: Capsule())
            .foregroundStyle(.tint)
    }
}

/// Pronunciation with the system voices (offline).
@MainActor
final class Speech {
    static let shared = Speech()
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        synthesizer.speak(utterance)
    }
}

/// iOS built-in dictionary (works offline with downloaded dictionaries).
struct SystemDictionaryView: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
