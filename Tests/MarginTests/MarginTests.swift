import Testing
import PocketKit
@testable import Margin

@MainActor
@Suite struct MarginTests {
    @Test func manifestIsLocalized() {
        let manifest = MarginModule.manifest
        #expect(!manifest.name.isEmpty)
        #expect(manifest.name != "margin.name")
    }
}
