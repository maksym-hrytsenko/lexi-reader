import SwiftUI
import LexiReaderCore

/// A Ukrainian/Russian book was imported: it has to be prepared first. The main way is the
/// subscription workflow on the Mac; the API is an optional shortcut.
struct ForeignBookSheet: View {
    let model: AppModel
    let source: SourceDocument
    let prepareWithAPI: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(L("lexi-reader.foreign.title"), value: source.title)
                    LabeledContent(L("lexi-reader.foreign.language"), value: L("lexi-reader.language.\(source.language)"))
                    LabeledContent(L("lexi-reader.foreign.words"), value: source.wordCount.formatted())
                } footer: {
                    Text(L("lexi-reader.foreign.explain"))
                }
                Section(L("lexi-reader.foreign.subscription")) {
                    Text(L("lexi-reader.foreign.subscription.steps"))
                        .font(.callout)
                    Text("python3 tools/lexi.py split <file>")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Section {
                    Button {
                        dismiss()
                        prepareWithAPI("B1")
                    } label: {
                        Label(L("lexi-reader.foreign.api"), systemImage: "wand.and.stars")
                    }
                    .disabled(model.settings.apiClient == nil)
                } footer: {
                    Text(model.settings.apiClient == nil ? L("lexi-reader.foreign.api.noKey") : L("lexi-reader.foreign.api.hint"))
                }
            }
            .navigationTitle(L("lexi-reader.foreign.heading"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("lexi-reader.close")) { dismiss() } } }
        }
    }
}

/// Level, model and cost before starting an API preparation.
struct PrepareSheet: View {
    let model: AppModel
    let source: SourceDocument
    @State private var level: String
    @State private var modelID: String
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, source: SourceDocument, initialLevel: String) {
        self.model = model
        self.source = source
        _level = State(initialValue: initialLevel)
        _modelID = State(initialValue: model.settings.apiModelID)
    }

    private var claude: ClaudeModel { ClaudeModel.with(id: modelID) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L("lexi-reader.foreign.title"), value: source.title)
                    LabeledContent(L("lexi-reader.foreign.words"), value: source.wordCount.formatted())
                }
                Section {
                    Picker(L("lexi-reader.prepare.level"), selection: $level) {
                        ForEach(CEFRLevel.adaptable, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                        if source.language == "en" { Text(L("lexi-reader.level.original")).tag(Edition.originalLevel) }
                    }
                    Picker(L("lexi-reader.settings.model"), selection: $modelID) {
                        ForEach(ClaudeModel.all) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    Text(L("lexi-reader.prepare.levelHint"))
                }
                Section {
                    LabeledContent(L("lexi-reader.prepare.estimate"), value: String(format: "≈ $%.2f", claude.estimatedBookCost(words: source.wordCount)))
                    let done = model.preparation.doneCount(workID: source.workID, level: level)
                    if done > 0 { LabeledContent(L("lexi-reader.prepare.resume"), value: "\(done)") }
                } footer: {
                    Text(L("lexi-reader.prepare.costHint"))
                }
                Section {
                    Button {
                        guard let client = model.settings.apiKey.isEmpty ? nil : AnthropicClient(apiKey: model.settings.apiKey, model: claude) else { return }
                        model.preparation.start(source: source, level: level, client: client)
                        dismiss()
                    } label: {
                        Label(L("lexi-reader.prepare.start"), systemImage: "play.fill")
                    }
                    .disabled(model.settings.apiKey.isEmpty || model.preparation.isRunning)
                }
            }
            .navigationTitle(L("lexi-reader.prepare.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("lexi-reader.close")) { dismiss() } } }
        }
    }
}
