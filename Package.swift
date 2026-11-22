// swift-tools-version:6.0
import PackageDescription

// A Pocket module. It is built only inside the Pocket hub, which places this package
// next to pocket-kit (../pocket-kit). For standalone work clone pocket-kit next to this repo.
let package = Package(
    name: "pocket-margin",
    defaultLocalization: "uk",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "Margin", targets: ["Margin"]),
    ],
    dependencies: [
        .package(name: "pocket-kit", path: "../pocket-kit"),
    ],
    targets: [
        .target(
            name: "Margin",
            dependencies: [.product(name: "PocketKit", package: "pocket-kit")],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "MarginTests", dependencies: ["Margin"]),
    ]
)
