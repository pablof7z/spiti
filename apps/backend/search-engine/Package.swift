// swift-tools-version: 5.9
import Foundation
import PackageDescription

let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Native").path
let package = Package(
    name: "SpitiSearch",
    platforms: [.macOS("14.5")],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2")],
    targets: [
        .systemLibrary(name: "notes_peerFFI"),
        .target(
            name: "NotesPeer",
            dependencies: ["notes_peerFFI"],
            linkerSettings: [
                .unsafeFlags(["-L", native, "-lnotes_peer"]),
                .linkedFramework("Network", .when(platforms: [.macOS])),
                .linkedFramework("SystemConfiguration", .when(platforms: [.macOS])),
                .linkedLibrary("ssl", .when(platforms: [.linux])),
                .linkedLibrary("crypto", .when(platforms: [.linux])),
                .linkedLibrary("resolv")
            ]
        ),
        .executableTarget(
            name: "spiti-search-engine",
            dependencies: ["NotesPeer", .product(name: "Yams", package: "Yams")]
        ),
        .testTarget(name: "ViewQueryTests", dependencies: ["spiti-search-engine"])
    ]
)
