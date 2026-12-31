// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiExtensionPoints",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
    products: [
        .library(name: "SpitiExtensionPoints", targets: ["SpitiExtensionPoints"]),
    ],
    targets: [
        .target(
            name: "SpitiExtensionPoints",
            path: "Sources/SpitiExtensionPoints"
        ),
        .testTarget(
            name: "SpitiExtensionPointsTests",
            dependencies: ["SpitiExtensionPoints"],
            path: "Tests/SpitiExtensionPointsTests"
        ),
    ]
)
