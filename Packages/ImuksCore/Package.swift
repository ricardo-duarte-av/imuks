// swift-tools-version: 6.2
import PackageDescription

// Everything without UI. Must keep building on Linux: `scripts/test-core.sh` runs these tests in Docker.
let package = Package(
    name: "ImuksCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "ImuksCore", targets: ["GomuksProtocol", "GomuksNetwork", "ImuksDatabase", "ImuksRichText", "ImuksData", "ImuksModels"]),
        // A made-up gomuks, for UI tests and screenshots. Debug builds only.
        .library(name: "ImuksDemo", targets: ["ImuksDemo"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "GomuksProtocol"),
        .target(name: "GomuksNetwork", dependencies: ["GomuksProtocol"]),
        .target(name: "ImuksDatabase", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "ImuksRichText"),
        .target(name: "ImuksData", dependencies: ["GomuksProtocol", "GomuksNetwork", "ImuksDatabase", "ImuksRichText"]),
        // What the screens show and do, without the screens: testable where there is no UIKit.
        .target(name: "ImuksModels", dependencies: ["ImuksData"], swiftSettings: [.defaultIsolation(MainActor.self)]),
        .target(name: "ImuksDemo", dependencies: ["ImuksData"]),
        .testTarget(
            name: "GomuksProtocolTests",
            dependencies: ["GomuksProtocol"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "GomuksNetworkTests", dependencies: ["GomuksNetwork"]),
        .testTarget(name: "ImuksRichTextTests", dependencies: ["ImuksRichText"]),
        .testTarget(name: "ImuksDataTests", dependencies: ["ImuksData"]),
        .testTarget(name: "ImuksModelsTests", dependencies: ["ImuksModels", "ImuksDemo"]),
    ]
)
