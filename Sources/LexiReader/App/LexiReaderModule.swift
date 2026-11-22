import SwiftUI
import PocketKit
import LexiReaderCore

/// Entry point the Pocket hub uses (see `entry` in pocket-module.json).
public enum LexiReaderModule: HubModule {
    public static var manifest: ModuleManifest {
        ModuleManifest(
            name: L("lexi-reader.name"),
            summary: L("lexi-reader.summary"),
            icon: ModuleIcon(image: "LexiReaderIcon", bundle: .module, symbol: "book.pages", tint: .indigo),
            presentation: .fullScreen,
            settings: [
                .choice(SettingsModel.translationLanguageKey,
                        title: L("lexi-reader.settings.translationLanguage"),
                        footer: L("lexi-reader.settings.translationLanguage.footer"),
                        options: [
                            .init(value: TranslationLanguage.uk.rawValue, title: L("lexi-reader.language.uk")),
                            .init(value: TranslationLanguage.ru.rawValue, title: L("lexi-reader.language.ru")),
                        ],
                        default: TranslationLanguage.uk.rawValue),
            ]
        )
    }

    /// Books shared to Pocket (AirDrop, Files, "Open in…") with a `documentTypes` extension.
    public static func didLaunch(context: ModuleContext) {
        let model = LexiRuntime.model(for: context)
        context.onOpenFile { url in model.importFile(url) }
    }

    public static func makeRootView(context: ModuleContext) -> some View {
        LexiReaderRootView(model: LexiRuntime.model(for: context), showsExit: true)
    }
}

/// The module UI, also used by the standalone app (`showsExit: false`).
public struct LexiReaderRootView: View {
    @State private var model: AppModel
    private let showsExit: Bool

    init(model: AppModel, showsExit: Bool) {
        _model = State(initialValue: model)
        self.showsExit = showsExit
    }

    /// For the standalone app: a root view over a context the app creates itself.
    public init(context: ModuleContext) {
        self.init(model: LexiRuntime.model(for: context), showsExit: false)
    }

    public var body: some View {
        TabView {
            LibraryView(model: model, showsExit: showsExit)
                .tabItem { Label(L("lexi-reader.tab.library"), systemImage: "books.vertical") }
            WordsView(model: model, showsExit: showsExit)
                .tabItem { Label(L("lexi-reader.tab.words"), systemImage: "character.book.closed") }
            SettingsView(model: model, showsExit: showsExit)
                .tabItem { Label(L("lexi-reader.tab.settings"), systemImage: "gearshape") }
        }
        .overlay(alignment: .top) { ToastView(toast: model.toast) }
        .fullScreenCover(item: Binding(
            get: { model.openBookID.map(OpenBook.init) },
            set: { model.openBookID = $0?.id })) { open in
            ReaderContainer(model: model, bookID: open.id)
        }
        .onAppear {
            model.settings.reloadFromDefaults()
            #if DEBUG
            model.applyDebugLaunchArguments()
            #endif
        }
    }

    struct OpenBook: Identifiable {
        let id: String
    }
}

/// "Back to Pocket" button shown in every tab when embedded in the hub.
struct ExitButton: ToolbarContent {
    let model: AppModel
    let shows: Bool

    var body: some ToolbarContent {
        if shows {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    model.context.exitToHub()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .accessibilityLabel(L("lexi-reader.exit"))
            }
        }
    }
}

struct ToastView: View {
    let toast: AppModel.Toast?

    var body: some View {
        if let toast {
            Text(toast.text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(toast.isError ? AnyShapeStyle(Color.red.opacity(0.9)) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .foregroundStyle(toast.isError ? Color.white : Color.primary)
                .shadow(radius: 6, y: 2)
                .padding(.top, 8)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(toast.id)
                .animation(.spring, value: toast.id)
        }
    }
}
