import Foundation
import Observation
import Security
import SwiftUI
import LexiReaderCore

/// Localized string from the module bundle (keys start with "lexi-reader.").
func L(_ key: String) -> String {
    NSLocalizedString(key, bundle: .module, comment: "")
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: NSLocalizedString(key, bundle: .module, comment: ""), arguments: arguments)
}

/// Secrets (API key, bot key) live in the Keychain, never in UserDefaults.
enum Keychain {
    static let service = "pocket.lexi-reader"

    static func read(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// How translations are laid out in the reader.
enum TranslationLayout: String, CaseIterable, Identifiable {
    /// English only (the default): a word's translation on tap, a sentence's or paragraph's on long press.
    case off
    /// Optional parallel mode: the translation under every paragraph.
    case paragraph
    var id: String { rawValue }
}

enum ReaderTheme: String, CaseIterable, Identifiable {
    case system, light, sepia, gray, dark, black, custom
    var id: String { rawValue }
}

enum ReaderFont: String, CaseIterable, Identifiable {
    case system, serif, rounded, georgia, palatino, charter, iowan, avenir, baskerville
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "SF Pro"
        case .serif: "New York"
        case .rounded: "SF Rounded"
        case .georgia: "Georgia"
        case .palatino: "Palatino"
        case .charter: "Charter"
        case .iowan: "Iowan Old Style"
        case .avenir: "Avenir Next"
        case .baskerville: "Baskerville"
        }
    }

    func uiFont(size: CGFloat, bold: Bool = false) -> UIFont {
        let weight: UIFont.Weight = bold ? .semibold : .regular
        func designed(_ design: UIFontDescriptor.SystemDesign) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        }
        let named: String?
        switch self {
        case .system: return UIFont.systemFont(ofSize: size, weight: weight)
        case .serif: return designed(.serif)
        case .rounded: return designed(.rounded)
        case .georgia: named = bold ? "Georgia-Bold" : "Georgia"
        case .palatino: named = bold ? "Palatino-Bold" : "Palatino-Roman"
        case .charter: named = bold ? "Charter-Bold" : "Charter-Roman"
        case .iowan: named = bold ? "IowanOldStyle-Bold" : "IowanOldStyle-Roman"
        case .avenir: named = bold ? "AvenirNext-DemiBold" : "AvenirNext-Regular"
        case .baskerville: named = bold ? "Baskerville-SemiBold" : "Baskerville"
        }
        return named.flatMap { UIFont(name: $0, size: size) } ?? UIFont.systemFont(ofSize: size, weight: weight)
    }
}

/// All user preferences, stored in the module's own defaults (`context.defaults`).
/// Secrets go to the Keychain.
@MainActor
@Observable
final class SettingsModel {
    @ObservationIgnored private let defaults: UserDefaults

    /// Keys shared with the manifest settings rendered by the hub.
    static let translationLanguageKey = "translationLanguage"

    var translationLanguage: TranslationLanguage { didSet { defaults.set(translationLanguage.rawValue, forKey: Self.translationLanguageKey) } }
    var fontSize: Double { didSet { defaults.set(fontSize, forKey: "reader.fontSize") } }
    var font: ReaderFont { didSet { defaults.set(font.rawValue, forKey: "reader.font") } }
    var lineSpacing: Double { didSet { defaults.set(lineSpacing, forKey: "reader.lineSpacing") } }
    var paragraphSpacing: Double { didSet { defaults.set(paragraphSpacing, forKey: "reader.paragraphSpacing") } }
    var margins: Double { didSet { defaults.set(margins, forKey: "reader.margins") } }
    var theme: ReaderTheme { didSet { defaults.set(theme.rawValue, forKey: "reader.theme") } }
    var customBackground: String { didSet { defaults.set(customBackground, forKey: "reader.customBackground") } }
    var layout: TranslationLayout { didSet { defaults.set(layout.rawValue, forKey: "reader.layout") } }
    var translationScale: Double { didSet { defaults.set(translationScale, forKey: "reader.translationScale") } }
    var justify: Bool { didSet { defaults.set(justify, forKey: "reader.justify") } }
    var markSavedWords: Bool { didSet { defaults.set(markSavedWords, forKey: "reader.markSavedWords") } }

    var apiModelID: String { didSet { defaults.set(apiModelID, forKey: "api.model") } }
    /// Use the API live for words/sentences of books without prepared translations.
    var liveAPI: Bool { didSet { defaults.set(liveAPI, forKey: "api.live") } }
    var botURL: String { didSet { defaults.set(botURL, forKey: "bot.url") } }
    /// The user's own Telegram id: the bot adds words only to this user's profile.
    /// Entered in the settings (shown by /reader), never stored in the repository.
    var botTelegramID: String { didSet { defaults.set(botTelegramID, forKey: "bot.telegramID") } }

    var apiKey: String { didSet { Keychain.write(apiKey, for: "anthropic-api-key") } }
    var botToken: String { didSet { Keychain.write(botToken, for: "bot-token") } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: [
            Self.translationLanguageKey: TranslationLanguage.uk.rawValue,
            "reader.fontSize": 19.0, "reader.font": ReaderFont.serif.rawValue, "reader.lineSpacing": 1.35,
            "reader.paragraphSpacing": 0.8, "reader.margins": 20.0, "reader.theme": ReaderTheme.system.rawValue,
            "reader.customBackground": "#F4EBDD", "reader.layout": TranslationLayout.off.rawValue,
            "reader.translationScale": 0.85, "reader.justify": false, "reader.markSavedWords": true,
            "api.model": ClaudeModel.defaultModel.id, "api.live": true, "bot.url": "", "bot.telegramID": "",
        ])
        // Version 1 showed the parallel translation by default; the reader is English-only now
        // and the parallel mode is an opt-in setting, so a stored "paragraph" is reset once.
        if !defaults.bool(forKey: "reader.layout.englishOnlyDefault") {
            defaults.set(true, forKey: "reader.layout.englishOnlyDefault")
            defaults.removeObject(forKey: "reader.layout")
        }
        translationLanguage = TranslationLanguage(rawValue: defaults.string(forKey: Self.translationLanguageKey) ?? "") ?? .uk
        fontSize = defaults.double(forKey: "reader.fontSize")
        font = ReaderFont(rawValue: defaults.string(forKey: "reader.font") ?? "") ?? .serif
        lineSpacing = defaults.double(forKey: "reader.lineSpacing")
        paragraphSpacing = defaults.double(forKey: "reader.paragraphSpacing")
        margins = defaults.double(forKey: "reader.margins")
        theme = ReaderTheme(rawValue: defaults.string(forKey: "reader.theme") ?? "") ?? .system
        customBackground = defaults.string(forKey: "reader.customBackground") ?? "#F4EBDD"
        layout = TranslationLayout(rawValue: defaults.string(forKey: "reader.layout") ?? "") ?? .off
        translationScale = defaults.double(forKey: "reader.translationScale")
        justify = defaults.bool(forKey: "reader.justify")
        markSavedWords = defaults.bool(forKey: "reader.markSavedWords")
        apiModelID = defaults.string(forKey: "api.model") ?? ClaudeModel.defaultModel.id
        liveAPI = defaults.bool(forKey: "api.live")
        botURL = defaults.string(forKey: "bot.url") ?? ""
        botTelegramID = defaults.string(forKey: "bot.telegramID") ?? ""
        apiKey = Keychain.read("anthropic-api-key")
        botToken = Keychain.read("bot-token")
    }

    /// Re-reads values the hub may have changed in its settings screen.
    func reloadFromDefaults() {
        let language = TranslationLanguage(rawValue: defaults.string(forKey: Self.translationLanguageKey) ?? "") ?? .uk
        if language != translationLanguage { translationLanguage = language }
    }

    var apiModel: ClaudeModel { ClaudeModel.with(id: apiModelID) }

    var apiClient: AnthropicClient? {
        apiKey.isEmpty ? nil : AnthropicClient(apiKey: apiKey, model: apiModel)
    }

    var botClient: BotClient? { BotClient(baseURL: botURL, token: botToken, telegramID: botTelegramID) }

    var isBotConnected: Bool { botClient != nil }
}
