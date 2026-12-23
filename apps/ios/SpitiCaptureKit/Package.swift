// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpitiCaptureKit",
    platforms: [.iOS("17.5"), .macCatalyst("17.5"), .macOS(.v14)],
    products: [
        .library(name: "SpitiCaptureKit", targets: ["SpitiCaptureKit"]),
    ],
    targets: [
        .target(
            name: "SpitiCaptureKit",
            path: "Sources/SpitiCaptureKit"
        ),
        .testTarget(
            name: "SpitiCaptureKitTests",
            dependencies: ["SpitiCaptureKit"],
            path: "Tests/SpitiCaptureKitTests"
        ),
    ]
)
