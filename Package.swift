// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NemuOki", platforms: [.macOS(.v14)],
    products: [
        .library(name: "NemuOki", targets: ["NemuOki"]),
        .executable(name: "nemuoki", targets: ["NemuOkiCLI"])
    ],
    targets: [
        .target(name: "NemuOki"),
        .executableTarget(name: "NemuOkiCLI", dependencies: ["NemuOki"]),
        .testTarget(name: "NemuOkiTests", dependencies: ["NemuOki"])
    ]
)
