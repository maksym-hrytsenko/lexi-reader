import SwiftUI
import PocketKit
import LexiReader

/// Lexi Reader outside the Pocket hub: creates the module context the hub would provide
/// (own defaults suite and storage folder) and shows the same root view.
@main
struct LexiReaderApp: App {
    @MainActor private static let context: ModuleContext = {
        let id = "lexi-reader"
        let defaults = UserDefaults(suiteName: ModuleContext.defaultsSuiteName(for: id)) ?? .standard
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let context = ModuleContext(moduleID: id, defaults: defaults,
                                    storageDirectory: support.appendingPathComponent("Modules/\(id)", isDirectory: true))
        LexiReaderModule.didLaunch(context: context)
        return context
    }()

    var body: some Scene {
        WindowGroup {
            LexiReaderRootView(context: Self.context)
                .onOpenURL { url in Self.context.deliverOpenFile(url) }
        }
    }
}
