#!/bin/sh
set -eu

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
output="$root/build/notes-peer"
products="$root/target"
generated="$output/generated"
package="$output/NotesPeer"
mkdir -p "$generated" "$package/Sources/NotesPeer" "$output/Headers"
export CARGO_TARGET_DIR="$products"
export IPHONEOS_DEPLOYMENT_TARGET=17.5
export MACOSX_DEPLOYMENT_TARGET=14.5

cargo rustc --locked -p notes-peer --lib --crate-type cdylib
cargo run --locked -p notes-peer --features bindgen --bin notes-peer-bindgen -- \
    generate "$products/debug/libnotes_peer.dylib" --library --language swift --out-dir "$generated"
cargo build --locked -p notes-peer --release --lib --target aarch64-apple-ios
cargo build --locked -p notes-peer --release --lib --target aarch64-apple-ios-sim
cargo build --locked -p notes-peer --release --lib --target aarch64-apple-ios-macabi

cp "$generated/notes_peer.swift" "$package/Sources/NotesPeer/"
cp "$generated/notes_peerFFI.h" "$output/Headers/"
cp "$generated/notes_peerFFI.modulemap" "$output/Headers/module.modulemap"
if [ -d "$package/NotesPeerFFI.xcframework" ]; then
    rm -r "$package/NotesPeerFFI.xcframework"
fi
xcodebuild -create-xcframework \
    -library "$products/aarch64-apple-ios/release/libnotes_peer.a" -headers "$output/Headers" \
    -library "$products/aarch64-apple-ios-sim/release/libnotes_peer.a" -headers "$output/Headers" \
    -library "$products/aarch64-apple-ios-macabi/release/libnotes_peer.a" -headers "$output/Headers" \
    -output "$package/NotesPeerFFI.xcframework"

cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotesPeer",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [.library(name: "NotesPeer", targets: ["NotesPeer"])],
    targets: [
        .binaryTarget(name: "notes_peerFFI", path: "NotesPeerFFI.xcframework"),
        .target(
            name: "NotesPeer",
            dependencies: ["notes_peerFFI"],
            linkerSettings: [
                .linkedFramework("Network"), .linkedFramework("SystemConfiguration"),
                .linkedLibrary("resolv")
            ]
        )
    ]
)
SWIFT
