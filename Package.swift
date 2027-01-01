// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeuJDM",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "NeuJDMCore", targets: ["NeuJDMCore"]),
        .executable(name: "NeuJDMApp", targets: ["NeuJDMApp"]),
        .executable(name: "NeuJDMBackgroundAgent", targets: ["NeuJDMBackgroundAgent"]),
        .library(name: "NeuJDMDownload", targets: ["NeuJDMDownload"]),
        .executable(name: "NeuJDMFixtureDemo", targets: ["NeuJDMFixtureDemo"])
    ],
    targets: [
        .target(name: "NeuJDMCore"),
        .executableTarget(
            name: "NeuJDMApp",
            dependencies: ["NeuJDMCore"]
        ),
        .executableTarget(
            name: "NeuJDMBackgroundAgent",
            dependencies: ["NeuJDMCore"]
        ),
        .target(
            name: "NeuJDMDownload",
            dependencies: ["NeuJDMCore"]
        ),
        .executableTarget(
            name: "NeuJDMFixtureDemo",
            dependencies: ["NeuJDMCore", "NeuJDMDownload"],
            resources: [.copy("Resources/synthetic-payload.txt")]
        ),
        .testTarget(
            name: "NeuJDMDownloadTests",
            dependencies: ["NeuJDMCore", "NeuJDMDownload"],
            path: "SwiftTests/NeuJDMDownloadTests"
        ),
        .testTarget(
            name: "NeuJDMCoreTests",
            dependencies: ["NeuJDMCore"],
            path: "SwiftTests/NeuJDMCoreTests"
        )
    ]
)
