// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiMosaicoPlugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "SpitiMosaicoPlugin", targets: ["SpitiMosaicoPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiExtensionPoints"),
    ],
    targets: [
        .target(
            name: "SpitiMosaicoPlugin",
            dependencies: ["SpitiExtensionPoints"],
            path: "Sources/SpitiMosaicoPlugin"
        ),
    ]
)
