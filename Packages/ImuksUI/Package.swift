// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ImuksUI",
    defaultLocalization: "en",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "ImuksUI", targets: ["ImuksUI"]),
    ],
    dependencies: [.package(path: "../ImuksCore")],
    targets: [
        .target(
            name: "ImuksUI",
            dependencies: [.product(name: "ImuksCore", package: "ImuksCore")],
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
