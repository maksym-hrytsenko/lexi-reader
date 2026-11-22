// swift-tools-version:6.0
import PackageDescription

// Lexi Reader as a Pocket module. Inside the hub this package sits next to pocket-kit
// (../pocket-kit); for standalone work keep pocket-kit cloned next to this repository.
// The standalone app (Standalone/) wraps the same library product.
let package = Package(
    name: "pocket-lexi-reader",
    defaultLocalization: "uk",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "LexiReader", targets: ["LexiReader"]),
    ],
    dependencies: [
        .package(name: "pocket-kit", path: "../pocket-kit"),
    ],
    targets: [
        // Book format, importers, text analysis, lexicon, prompts, AI client. No UI.
        .target(name: "LexiReaderCore", resources: [.process("Resources")]),
        // Library, reading state, vocabulary and the SQLite lexicon/lookup cache.
        .target(name: "LexiReaderStorage", dependencies: ["LexiReaderCore"]),
        // Screens, services, localization and the hub entry point.
        .target(
            name: "LexiReader",
            dependencies: [
                "LexiReaderCore",
                "LexiReaderStorage",
                .product(name: "PocketKit", package: "pocket-kit"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "LexiReaderCoreTests", dependencies: ["LexiReaderCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LexiReaderStorageTests", dependencies: ["LexiReaderStorage"]),
        .testTarget(name: "LexiReaderTests", dependencies: ["LexiReader"]),
    ],
    swiftLanguageModes: [.v5]
)
