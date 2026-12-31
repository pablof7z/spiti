// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiBrowserPlugin",
    platforms: [.iOS("18.4"), .macCatalyst("18.4"), .macOS(.v14)],
    products: [
        .library(name: "SpitiBrowserPlugin", targets: ["SpitiBrowserPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiExtensionPoints"),
    ],
    targets: [
        .target(
            name: "SpitiBrowserPlugin",
            dependencies: ["SpitiExtensionPoints"],
            path: "Sources/SpitiBrowserPlugin"
        ),
        .testTarget(
            name: "SpitiBrowserPluginTests",
            dependencies: [
                "SpitiBrowserPlugin",
                "SpitiExtensionPoints",
            ],
            path: "Tests/SpitiBrowserPluginTests"
        ),
    ]
)
