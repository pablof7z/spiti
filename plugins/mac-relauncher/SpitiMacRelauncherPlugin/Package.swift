// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiMacRelauncherPlugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "SpitiMacRelauncherPlugin", targets: ["SpitiMacRelauncherPlugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiPluginKit"),
    ],
    targets: [
        .target(
            name: "SpitiMacRelauncherPlugin",
            dependencies: [
                "SpitiPluginKit",
            ],
            path: "Sources/SpitiMacRelauncherPlugin"
        ),
        .testTarget(
            name: "SpitiMacRelauncherPluginTests",
            dependencies: [
                "SpitiMacRelauncherPlugin",
                "SpitiPluginKit",
            ],
            path: "Tests/SpitiMacRelauncherPluginTests"
        ),
    ]
)
