// swift-tools-version: 6.2
import PackageDescription

// Everything without UI. Must keep building on Linux: `scripts/test-core.sh` runs these tests in Docker.
let package = Package(
    name: "ImuksCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "GomuksProtocol", targets: ["GomuksProtocol"]),
        .library(name: "GomuksNetwork", targets: ["GomuksNetwork"]),
    ],
    targets: [
        .target(name: "GomuksProtocol"),
        .target(name: "GomuksNetwork", dependencies: ["GomuksProtocol"]),
        .testTarget(
            name: "GomuksProtocolTests",
            dependencies: ["GomuksProtocol"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "GomuksNetworkTests", dependencies: ["GomuksNetwork"]),
    ]
)
