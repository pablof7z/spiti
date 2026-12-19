// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiTTS29Plugin",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "SpitiTTS29Plugin", targets: ["SpitiTTS29Plugin"]),
    ],
    dependencies: [
        .package(path: "../../../apps/ios/SpitiPluginKit"),
        .package(url: "https://github.com/pablof7z/tts29.git", branch: "main"),
    ],
    targets: [
        .target(
            name: "SpitiTTS29Plugin",
            dependencies: [
                "SpitiPluginKit",
                .product(name: "TTS29PlaybackUI", package: "tts29"),
            ],
            path: "Sources/SpitiTTS29Plugin"
        ),
    ]
)
