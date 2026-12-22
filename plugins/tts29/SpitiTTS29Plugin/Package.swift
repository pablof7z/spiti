// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let siblingTTS29 = packageDir
    .deletingLastPathComponent() // plugins/tts29
    .deletingLastPathComponent() // plugins
    .deletingLastPathComponent() // household
    .deletingLastPathComponent() // Work
    .appendingPathComponent("tts29")

let hasLocalTTS29 = FileManager.default.fileExists(
    atPath: siblingTTS29.appendingPathComponent("Package.swift").path
)

var packageDependencies: [Package.Dependency] = [
    .package(path: "../../../apps/ios/SpitiPluginKit"),
]
var targetDependencies: [Target.Dependency] = [
    "SpitiPluginKit",
]

if hasLocalTTS29 {
    packageDependencies.append(.package(path: "../../../../tts29"))
    targetDependencies.append(.product(name: "TTS29PlaybackUI", package: "tts29"))
    targetDependencies.append(.product(name: "TTS29PlayerBridge", package: "tts29"))
}

let package = Package(
    name: "SpitiTTS29Plugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "SpitiTTS29Plugin", targets: ["SpitiTTS29Plugin"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "SpitiTTS29Plugin",
            dependencies: targetDependencies,
            path: "Sources/SpitiTTS29Plugin"
        ),
        .testTarget(
            name: "SpitiTTS29PluginTests",
            dependencies: ["SpitiTTS29Plugin", "SpitiPluginKit"],
            path: "Tests/SpitiTTS29PluginTests"
        ),
    ]
)
