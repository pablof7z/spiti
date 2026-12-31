// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

// Resolve sibling `tts29` checkout whether building from the main checkout
// (`Work/household`) or an isolated git worktree (`Work/household/.worktrees/<name>`).
func resolveLocalTTS29Path(from dir: URL) -> String? {
    var cursor = dir
    for depth in 1...8 {
        cursor = cursor.deletingLastPathComponent()
        let candidate = cursor.appendingPathComponent("tts29")
        if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Package.swift").path) {
            return Array(repeating: "..", count: depth).joined(separator: "/") + "/tts29"
        }
        if cursor.path == "/" {
            break
        }
    }
    return nil
}

let localTTS29RelativePath = resolveLocalTTS29Path(from: packageDir)

var packageDependencies: [Package.Dependency] = [
    .package(path: "../../../apps/ios/SpitiExtensionPoints"),
]
var targetDependencies: [Target.Dependency] = [
    "SpitiExtensionPoints",
]

if let localTTS29RelativePath {
    packageDependencies.append(.package(path: localTTS29RelativePath))
    targetDependencies.append(.product(name: "TTS29PlaybackUI", package: "tts29"))
    targetDependencies.append(.product(name: "TTS29PlayerBridge", package: "tts29"))
}

let package = Package(
    name: "SpitiTTS29Plugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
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
            dependencies: ["SpitiTTS29Plugin", "SpitiExtensionPoints"],
            path: "Tests/SpitiTTS29PluginTests"
        ),
    ]
)
