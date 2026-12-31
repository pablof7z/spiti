// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiTerminalPlugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
    products: [
        .library(name: "SpitiTerminalPlugin", targets: ["SpitiTerminalPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiExtensionPoints"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.5.1"),
    ],
    targets: [
        .target(
            name: "SpitiTerminalPlugin",
            dependencies: [
                "SpitiExtensionPoints",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Sources/SpitiTerminalPlugin"
        ),
        .testTarget(
            name: "SpitiTerminalPluginTests",
            dependencies: [
                "SpitiTerminalPlugin",
                "SpitiExtensionPoints",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Tests/SpitiTerminalPluginTests"
        ),
    ]
)
