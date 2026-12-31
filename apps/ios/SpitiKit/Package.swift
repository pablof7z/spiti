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
        .library(name: "SpitiMacHost", targets: ["SpitiMacHost"]),
    ],
    dependencies: [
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
                .product(name: "SpitiCaptureKit", package: "SpitiCaptureKit"),
                .product(name: "SpitiExtensionPoints", package: "SpitiExtensionPoints"),
            ],
            path: "Sources/SpitiDesignSystem"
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
