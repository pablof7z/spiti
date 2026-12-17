// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiMosaicoPlugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
    products: [
        .library(name: "SpitiMosaicoPlugin", targets: ["SpitiMosaicoPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiPluginKit"),
    ],
    targets: [
        .target(
            name: "SpitiMosaicoPlugin",
            dependencies: ["SpitiPluginKit"],
            path: "Sources/SpitiMosaicoPlugin"
        ),
    ]
)
