import SwiftUI
import PocketKit

/// First screen of the module. The hub already provides the NavigationStack,
/// the title and the back/settings buttons.
struct MarginRootView: View {
    let context: ModuleContext

    var body: some View {
        ContentUnavailableView(
            String(localized: "margin.empty.title", bundle: .module),
            systemImage: "sparkles",
            description: Text("margin.empty.message", bundle: .module)
        )
    }
}

#Preview {
    NavigationStack {
        MarginRootView(context: .preview(moduleID: "margin"))
    }
}
