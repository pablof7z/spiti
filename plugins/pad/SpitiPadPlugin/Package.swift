// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiPadPlugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "SpitiPadPlugin", targets: ["SpitiPadPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiExtensionPoints"),
    ],
    targets: [
        .target(
            name: "SpitiPadPlugin",
            dependencies: ["SpitiExtensionPoints"],
            path: "Sources/SpitiPadPlugin"
        ),
    ]
)
