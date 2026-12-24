// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ImuksUI",
    defaultLocalization: "en",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "ImuksUI", targets: ["ImuksUI"]),
    ],
    targets: [
        .target(
            name: "ImuksUI",
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
