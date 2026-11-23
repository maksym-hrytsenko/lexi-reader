import Foundation
import Testing
import UIKit
import PocketKit
@testable import LexiReader
@testable import LexiReaderCore
@testable import LexiReaderStorage

@MainActor
@Suite struct ModuleTests {
    @Test func manifestIsLocalized() {
        let manifest = LexiReaderModule.manifest
        #expect(manifest.name == "Lexi Reader")
        #expect(!manifest.summary.hasPrefix("lexi-reader."))
        #expect(manifest.settings.first?.key == SettingsModel.translationLanguageKey)
    }

    /// Every key used in code exists in uk, ru and en, and the three files have the same keys.
    @Test func localizationIsComplete() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/LexiReader").standardized
        func keys(_ lang: String) throws -> Set<String> {
            let text = try String(contentsOf: root.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings"), encoding: .utf8)
            let pattern = try Regex(#"^"(lexi-reader\.[^"]+)""#).anchorsMatchLineEndings()
            return Set(text.matches(of: pattern).compactMap { $0.output[1].substring.map(String.init) })
        }
        let uk = try keys("uk"), ru = try keys("ru"), en = try keys("en")
        #expect(uk == ru && ru == en)
        var used = Set<String>()
        for case let file as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: try Regex(#""(lexi-reader\.[a-zA-Z0-9._-]+)""#)) {
                if let key = match.output[1].substring { used.insert(String(key)) }
            }
        }
        #expect(used.subtracting(uk).isEmpty, "missing: \(used.subtracting(uk))")
        for theme in ReaderTheme.allCases { #expect(uk.contains("lexi-reader.theme.\(theme.rawValue)")) }
        for source in [LookupSource.book, .lexicon, .core, .onDevice, .api] { #expect(uk.contains("lexi-reader.source.\(source.rawValue)")) }
    }

    @Test func sampleBookIsBundledAndValid() throws {
        let url = try #require(LexiResources.sampleBookURL)
        let book = try LexiBookCodec.decode(Data(contentsOf: url))
        #expect(LexiBookValidator.validate(book).errors.isEmpty)
        #expect(book.work.title["uk"] == "Байки Езопа")
    }

    @Test func rendererMarksSentences() throws {
        let url = try #require(LexiResources.sampleBookURL)
        let book = try LexiBookCodec.decode(Data(contentsOf: url))
        let options = RenderOptions(font: .serif, fontSize: 18, lineSpacing: 1.3, paragraphSpacing: 0.8, layout: .paragraph,
                                    language: .uk, translationScale: 0.85, justify: false, markSaved: true, theme: .sepia,
                                    customBackground: "#FFFFFF", savedForms: ["fox"])
        let rendered = ChapterRenderer.render(book.chapters[0], options: options, showTranslations: true)
        let text = rendered.text.string as NSString
        let location = text.range(of: "hungry").location
        var range = NSRange()
        #expect(rendered.text.attribute(.lexiSentence, at: location, longestEffectiveRange: &range,
                                        in: NSRange(location: 0, length: text.length)) as? String == "0.0")
        #expect(text.substring(with: range) == book.chapters[0].paragraphs[0].sentences[0].en)
        #expect(text.contains("Дуже голодна Лисиця"))
        let translation = text.range(of: "Дуже голодна").location
        #expect(rendered.text.attribute(.lexiTranslation, at: translation, effectiveRange: nil) != nil)
        #expect(rendered.text.attribute(.underlineStyle, at: text.range(of: "hungry Fox").location + 7, effectiveRange: nil) != nil)
        let plain = ChapterRenderer.render(book.chapters[0], options: options, showTranslations: false)
        #expect(!(plain.text.string as NSString).contains("Дуже голодна"))
    }

    @Test func lookupUsesBookGlossThenCoreDictionary() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lexi-ui-\(UUID().uuidString)")
        let lexicon = try LexiconStore(url: directory.appendingPathComponent("lexicon.sqlite"))
        let defaults = UserDefaults(suiteName: "lexi-tests-\(UUID().uuidString)")!
        let settings = SettingsModel(defaults: defaults)
        let service = LookupService(lexicon: lexicon, translator: OnDeviceTranslator(), settings: settings)
        let url = try #require(LexiResources.sampleBookURL)
        let book = try LexiBookCodec.decode(Data(contentsOf: url))

        let sentence = book.chapters[1].paragraphs[0].sentences[7] // "The Hare lay down by the road and fell fast asleep."
        let word = try #require(WordLocator.word(in: sentence.en, at: (sentence.en as NSString).range(of: "fast").location))
        let lookup = service.instant(word: word, sentence: sentence, book: book)
        #expect(lookup.source == .book)
        #expect(lookup.lemma == "fall fast asleep")
        #expect(lookup.contextual["uk"] == "міцно заснув")
        #expect(lookup.entry?.pos == "idiom")

        let plain = Sentence(en: "The weather schedule changed.")
        let other = try #require(WordLocator.word(in: plain.en, at: 12))
        let fromCore = service.instant(word: other, sentence: plain, book: book)
        #expect(fromCore.source == .core)
        #expect(fromCore.general["uk"]?.isEmpty == false)
        #expect(!service.canUseAPI)
    }

    @Test func settingsPersistAndSecretsStayOutOfDefaults() {
        let defaults = UserDefaults(suiteName: "lexi-settings-\(UUID().uuidString)")!
        let settings = SettingsModel(defaults: defaults)
        #expect(settings.translationLanguage == .uk)
        settings.translationLanguage = .ru
        settings.fontSize = 22
        let reloaded = SettingsModel(defaults: defaults)
        #expect(reloaded.translationLanguage == .ru)
        #expect(reloaded.fontSize == 22)
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.lowercased().contains("apikey") && !$0.contains("token") })
    }

    @Test func readerIsEnglishOnlyByDefault() {
        let fresh = SettingsModel(defaults: UserDefaults(suiteName: "lexi-layout-\(UUID().uuidString)")!)
        #expect(fresh.layout == .off)

        // A version-1 install that stored the parallel layout is switched to English-only once…
        let old = UserDefaults(suiteName: "lexi-layout-\(UUID().uuidString)")!
        old.set(TranslationLayout.paragraph.rawValue, forKey: "reader.layout")
        let migrated = SettingsModel(defaults: old)
        #expect(migrated.layout == .off)
        // …and a parallel layout chosen afterwards is kept.
        migrated.layout = .paragraph
        #expect(SettingsModel(defaults: old).layout == .paragraph)
    }

    @Test func botNeedsTheTelegramID() {
        let defaults = UserDefaults(suiteName: "lexi-bot-\(UUID().uuidString)")!
        let settings = SettingsModel(defaults: defaults)
        settings.botURL = "https://bot.example.com"
        #expect(BotClient(baseURL: settings.botURL, token: "key", telegramID: settings.botTelegramID) == nil)
        settings.botTelegramID = "123456789"
        #expect(BotClient(baseURL: settings.botURL, token: "key", telegramID: settings.botTelegramID)?.telegramID == 123456789)
        #expect(SettingsModel(defaults: defaults).botTelegramID == "123456789")
    }

    @Test func botWordCarriesTheSentenceAndTranslations() throws {
        let book = try LexiBookCodec.decode(Data(contentsOf: #require(LexiResources.sampleBookURL)))
        let lookup = WordLookup(surface: "gave", lemma: "give up", pos: "phrasal verb",
                                contextual: ["uk": "здався", "ru": ""], general: ["uk": "здаватися"], source: .book)
        let sentence = Sentence(en: "At last he gave up.", uk: "Нарешті він здався.")
        let entry = VocabularyEntry(surface: "gave", lemma: "give up", pos: nil, translations: lookup.contextual, general: nil,
                                    sentence: sentence.en, sentenceTranslations: ["uk": "Нарешті він здався.", "ru": ""],
                                    bookID: book.id, bookTitle: "", level: nil)
        let word = AppModel.botWord(lookup, entry: entry, sentence: sentence, sentenceTranslation: "Наконец он сдался.",
                                    language: .ru, book: book)
        #expect(word.english == "give up")
        #expect(word.translations == ["uk": "здався"])
        #expect(word.sentence == "At last he gave up.")
        #expect(word.sentenceTranslations == ["uk": "Нарешті він здався.", "ru": "Наконец он сдался."])
        #expect(word.book == book.work.title(in: "en"))
    }
}
