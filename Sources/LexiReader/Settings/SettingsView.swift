import SwiftUI
import LexiReaderCore
import LexiReaderStorage

struct SettingsView: View {
    let model: AppModel
    let showsExit: Bool
    @State private var showsAppearance = false
    @State private var botCheck: String?
    @State private var checkingBot = false
    @State private var cacheCount = 0
    @State private var lexiconCount = 0

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    Picker(L("lexi-reader.settings.translationLanguage"), selection: $settings.translationLanguage) {
                        Text(L("lexi-reader.language.uk")).tag(TranslationLanguage.uk)
                        Text(L("lexi-reader.language.ru")).tag(TranslationLanguage.ru)
                    }
                    ParallelTranslationToggle(settings: settings)
                    Button(L("lexi-reader.reader.appearance")) { showsAppearance = true }
                } footer: {
                    Text(L("lexi-reader.settings.parallel.footer") + "\n\n" + L("lexi-reader.settings.interfaceLanguage"))
                }

                Section {
                    TextField(L("lexi-reader.settings.bot.url"), text: $settings.botURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    SecureField(L("lexi-reader.settings.bot.token"), text: $settings.botToken)
                    TextField(L("lexi-reader.settings.bot.telegramID"), text: $settings.botTelegramID)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                    if !settings.botTelegramID.isEmpty, BotClient.parseTelegramID(settings.botTelegramID) == nil {
                        Text(L("lexi-reader.settings.bot.telegramID.invalid")).font(.caption).foregroundStyle(.red)
                    }
                    Button {
                        checkingBot = true
                        Task {
                            defer { checkingBot = false }
                            guard let client = model.settings.botClient else { botCheck = L("lexi-reader.bot.notConnected"); return }
                            do {
                                let user = try await client.ping()
                                botCheck = L("lexi-reader.settings.bot.ok", user)
                                await model.flushBotOutbox()
                            } catch where BotError.isRetryable(error) {
                                botCheck = L("lexi-reader.settings.bot.offline")
                            } catch {
                                botCheck = AppModel.describeBotError(error)
                            }
                        }
                    } label: {
                        HStack { Text(L("lexi-reader.settings.bot.check")); if checkingBot { Spacer(); ProgressView() } }
                    }
                    .disabled(!model.settings.isBotConnected)
                    if let botCheck { Text(botCheck).font(.caption).foregroundStyle(.secondary) }
                    if model.queuedBotWords > 0 {
                        LabeledContent(L("lexi-reader.settings.bot.queue"), value: "\(model.queuedBotWords)")
                        Button(L("lexi-reader.settings.bot.sendQueue")) { Task { await model.flushBotOutbox() } }
                            .disabled(!model.settings.isBotConnected)
                    }
                } header: {
                    Text(L("lexi-reader.settings.bot"))
                } footer: {
                    Text(L("lexi-reader.settings.bot.footer"))
                }

                Section {
                    SecureField(L("lexi-reader.settings.apiKey"), text: $settings.apiKey)
                    Picker(L("lexi-reader.settings.model"), selection: $settings.apiModelID) {
                        ForEach(ClaudeModel.all) { model in
                            Text("\(model.name) · $\(model.input.formatted())/$\(model.output.formatted())").tag(model.id)
                        }
                    }
                    Toggle(L("lexi-reader.settings.liveAPI"), isOn: $settings.liveAPI)
                } header: {
                    Text(L("lexi-reader.settings.api"))
                } footer: {
                    Text(L("lexi-reader.settings.api.footer"))
                }

                Section {
                    LabeledContent(L("lexi-reader.settings.lexicon"), value: "\(lexiconCount + CoreLexicon.shared.count)")
                    LabeledContent(L("lexi-reader.settings.cache"), value: "\(cacheCount)")
                    Button(L("lexi-reader.settings.clearCache"), role: .destructive) {
                        try? model.lexicon?.clearCache()
                        refreshCounts()
                    }
                } header: {
                    Text(L("lexi-reader.settings.offline"))
                } footer: {
                    Text(L("lexi-reader.settings.offline.footer"))
                }

                Section {
                    LabeledContent(L("lexi-reader.settings.version"), value: "1.0")
                    Text(L("lexi-reader.settings.about"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L("lexi-reader.tab.settings"))
            .toolbar { ExitButton(model: model, shows: showsExit) }
            .sheet(isPresented: $showsAppearance) {
                AppearanceSheet(settings: model.settings, hasTranslations: true)
            }
            .onAppear(perform: refreshCounts)
        }
    }

    private func refreshCounts() {
        cacheCount = model.lexicon?.cacheCount ?? 0
        lexiconCount = model.lexicon?.entryCount ?? 0
    }
}
