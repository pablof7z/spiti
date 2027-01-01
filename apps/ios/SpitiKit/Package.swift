// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiKit",
    platforms: [
        .iOS("26.0"),
        .macCatalyst("26.0"),
    ],
    products: [
        .library(name: "SpitiCore", targets: ["SpitiCore"]),
        .library(name: "SpitiDesignSystem", targets: ["SpitiDesignSystem"]),
        .library(name: "SpitiPlatform", targets: ["SpitiPlatform"]),
        .library(name: "SpitiMarkdown", targets: ["SpitiMarkdown"]),
        .library(name: "SpitiMacHost", targets: ["SpitiMacHost"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.7.3"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.7.0"),
        .package(path: "../../../build/notes-peer/NotesPeer"),
        .package(path: "../SpitiCaptureKit"),
        .package(path: "../SpitiExtensionPoints"),
    ],
    targets: [
        .target(
            name: "SpitiCore",
            dependencies: [
                .product(name: "NotesPeer", package: "NotesPeer"),
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiCore"
        ),
        .target(
            name: "SpitiDesignSystem",
            dependencies: [
                "SpitiCore",
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiDesignSystem"
        ),
        .target(
            name: "SpitiPlatform",
            dependencies: [
                "SpitiCore",
                "SpitiDesignSystem",
                .product(name: "SpitiCaptureKit", package: "SpitiCaptureKit"),
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiPlatform"
        ),
        .target(
            name: "SpitiMarkdown",
            dependencies: [
                "SpitiCore",
                "SpitiDesignSystem",
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiMarkdown"
        ),
        .target(
            name: "SpitiMacHost",
            dependencies: [
                "SpitiCore",
                .product(name: "SpitiHost", package: "NotesPeer"),
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiMacHost"
        ),
    ]
)
