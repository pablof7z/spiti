// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiPluginKit",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
    products: [
        .library(name: "SpitiPluginKit", targets: ["SpitiPluginKit"]),
    ],
    targets: [
        .target(
            name: "SpitiPluginKit",
            path: "Sources/SpitiPluginKit"
        ),
    ]
)
