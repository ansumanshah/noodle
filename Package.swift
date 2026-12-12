// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Noodle",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "noodled", targets: ["NoodleDaemon"]),
        .executable(name: "noodle", targets: ["NoodleCLI"]),
        .executable(name: "noodle-machine", targets: ["NoodleMachine"]),
        .library(name: "NoodleCore", targets: ["NoodleCore"]),
        .library(name: "NoodleModels", targets: ["NoodleModels"]),
        .library(name: "NoodleRunners", targets: ["NoodleRunners"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
    ],
    targets: [
        // Foundation only. Shared by daemon, CLI and app. Never import NIO or SwiftUI here.
        .target(name: "NoodleCore", exclude: ["README.md"]),
        .target(name: "NoodleModels", dependencies: ["NoodleCore"], exclude: ["README.md"]),
        .target(name: "NoodleRunners", dependencies: ["NoodleCore"], exclude: ["README.md"]),
        .target(name: "NoodleVM", dependencies: ["NoodleCore"], exclude: ["README.md"]),
        .target(name: "NoodleImages", dependencies: ["NoodleCore"], exclude: ["README.md"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "NoodleEngine", dependencies: ["NoodleCore", "NoodleModels", "NoodleVM", "NoodleImages"], exclude: ["README.md"]),
        .target(name: "NoodleAPI", dependencies: [
            "NoodleCore", "NoodleEngine",
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
        ], exclude: ["README.md"]),
        .executableTarget(name: "NoodleDaemon", dependencies: ["NoodleCore", "NoodleEngine", "NoodleAPI"]),
        .executableTarget(name: "NoodleCLI", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners"]),
        // One process per running Linux machine. Not linked into noodled.
        .executableTarget(name: "NoodleMachine", exclude: ["README.md"]),
        .testTarget(name: "NoodleCoreTests", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners"], path: "tests/NoodleCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "NoodleEngineTests", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners", "NoodleImages", "NoodleVM", "NoodleEngine", "NoodleAPI", "NoodleCLI"], path: "tests/NoodleEngineTests"),
    ]
)
