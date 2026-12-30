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
        .executable(name: "NeuJDMBackgroundAgent", targets: ["NeuJDMBackgroundAgent"])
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
        .testTarget(
            name: "NeuJDMCoreTests",
            dependencies: ["NeuJDMCore"],
            path: "SwiftTests/NeuJDMCoreTests"
        )
    ]
)
