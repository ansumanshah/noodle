// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Noodle",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "noodled", targets: ["NoodleDaemon"]),
        .executable(name: "noodle", targets: ["NoodleCLI"]),
        .executable(name: "noodle-machine", targets: ["NoodleMachine"]),
        .executable(name: "noodle-runner-vm", targets: ["NoodleRunnerVM"]),
        .executable(name: "noodle-computer", targets: ["NoodleComputer"]),
        .executable(name: "noodle-database", targets: ["NoodleDatabase"]),
        .library(name: "NoodleCore", targets: ["NoodleCore"]),
        .library(name: "NoodleModels", targets: ["NoodleModels"]),
        .library(name: "NoodleRunners", targets: ["NoodleRunners"]),
        .library(name: "NoodleAgent", targets: ["NoodleAgent"]),
        .library(name: "NoodleData", targets: ["NoodleData"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.25.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.33.3"),
        .package(url: "https://github.com/vapor/mysql-nio.git", from: "1.10.0"),
        .package(url: "https://github.com/orlandos-nl/MongoKitten.git", from: "7.17.0"),
        // MongoKitten's own, to look up the servers of a cluster.
        .package(url: "https://github.com/orlandos-nl/DNSClient.git", from: "2.4.2"),
    ],
    targets: [
        // Foundation only. Shared by daemon, CLI and app. Never import NIO or SwiftUI here.
        .target(name: "NoodleCore", exclude: ["README.md"]),
        .target(name: "NoodleModels", dependencies: ["NoodleCore"], exclude: ["README.md"]),
        .target(name: "NoodleRunners", dependencies: ["NoodleCore"], exclude: ["README.md"]),
        // Databases. Linked into the app and noodle-database only: noodled and the CLI stay free of the database clients.
        .target(name: "NoodleData", dependencies: [
            "NoodleCore",
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSL", package: "swift-nio-ssl"),
            .product(name: "PostgresNIO", package: "postgres-nio"),
            .product(name: "MySQLNIO", package: "mysql-nio"),
            .product(name: "MongoClient", package: "MongoKitten"),
            .product(name: "DNSClient", package: "DNSClient"),
        ], exclude: ["README.md"]),
        // Answers one question for `noodle database` and exits (ADR 0049).
        .executableTarget(name: "NoodleDatabase", dependencies: ["NoodleCore", "NoodleData"], exclude: ["README.md"]),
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
        // `noodle agent`: coding agents in disposable containers (ADR 0010). Foundation only, drives the docker CLI.
        .target(name: "NoodleAgent", dependencies: ["NoodleCore"]),
        .executableTarget(name: "NoodleCLI", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners", "NoodleAgent"]),
        // One process per running Linux machine. Not linked into noodled.
        .executableTarget(name: "NoodleMachine", exclude: ["README.md"]),
        // One process per macOS runner VM (ADR 0036), apart from NoodleMachine so Linux machines stay lean.
        .executableTarget(name: "NoodleRunnerVM", dependencies: ["NoodleCore", "NoodleRunners", "NoodleVM"], exclude: ["README.md"]),
        // Runs inside macOS machines, not on the host (ADR 0035). System frameworks only.
        .executableTarget(name: "NoodleComputer", exclude: ["README.md"]),
        .testTarget(name: "NoodleCoreTests", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners"], path: "tests/NoodleCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "NoodleDataTests", dependencies: ["NoodleData", "NoodleCore"], path: "tests/NoodleDataTests"),
        .testTarget(name: "NoodleEngineTests", dependencies: ["NoodleCore", "NoodleModels", "NoodleRunners", "NoodleImages", "NoodleVM", "NoodleEngine", "NoodleAPI", "NoodleCLI", "NoodleAgent", "NoodleComputer"], path: "tests/NoodleEngineTests"),
    ]
)
