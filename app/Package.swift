// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NoodleApp",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NoodleApp", targets: ["NoodleApp"]),
    ],
    dependencies: [
        .package(name: "Noodle", path: ".."),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.8"),
        // Test-only: read the SwiftUI view tree.
        .package(url: "https://github.com/nalexn/ViewInspector.git", exact: "0.10.5"),
    ],
    targets: [
        .executableTarget(name: "NoodleApp", dependencies: [
            .product(name: "NoodleCore", package: "Noodle"),
            .product(name: "NoodleModels", package: "Noodle"),
            .product(name: "NoodleRunners", package: "Noodle"),
            .product(name: "NoodleAgent", package: "Noodle"),
            .product(name: "NoodleData", package: "Noodle"),
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ], resources: [.process("Resources/Localizable.xcstrings"), .process("Resources/apps.json"),
                       .process("Resources/m4-bugfix.json")]),
        .testTarget(name: "NoodleAppTests", dependencies: [
            "NoodleApp",
            .product(name: "NoodleCore", package: "Noodle"),
            .product(name: "NoodleModels", package: "Noodle"),
            .product(name: "NoodleRunners", package: "Noodle"),
            .product(name: "NoodleAgent", package: "Noodle"),
            .product(name: "NoodleData", package: "Noodle"),
            .product(name: "ViewInspector", package: "ViewInspector"),
        ], path: "tests/NoodleAppTests", exclude: ["Fixtures"]),
    ]
)
