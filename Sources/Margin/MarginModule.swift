import SwiftUI
import PocketKit

/// Entry point the Pocket hub uses (see `entry` in pocket-module.json).
public enum MarginModule: HubModule {
    public static var manifest: ModuleManifest {
        ModuleManifest(
            name: String(localized: "margin.name", bundle: .module),
            summary: String(localized: "margin.summary", bundle: .module),
            icon: ModuleIcon(symbol: "sparkles", tint: .indigo)
        )
    }

    public static func makeRootView(context: ModuleContext) -> some View {
        MarginRootView(context: context)
    }
}
