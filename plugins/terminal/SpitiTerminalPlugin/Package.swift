// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiTerminalPlugin",
    platforms: [.iOS("18.0"), .macCatalyst("18.0")],
    products: [
        .library(name: "SpitiTerminalPlugin", targets: ["SpitiTerminalPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiPluginKit"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.5.1"),
    ],
    targets: [
        .target(
            name: "SpitiTerminalPlugin",
            dependencies: [
                "SpitiPluginKit",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Sources/SpitiTerminalPlugin"
        ),
        .testTarget(
            name: "SpitiTerminalPluginTests",
            dependencies: [
                "SpitiTerminalPlugin",
                "SpitiPluginKit",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Tests/SpitiTerminalPluginTests"
        ),
    ]
)
