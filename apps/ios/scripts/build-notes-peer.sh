#!/bin/sh
set -eu

# Managed iOS/Mac Catalyst Rust XCFramework builder for Spiti+.
#
# Serializes concurrent worktree builds via an OS `flock` lock covering the full
# Cargo cross-compile, UniFFI bindgen, and `xcodebuild -create-xcframework` export
# into this worktree's `$root/build/notes-peer/`. Uses one shared, bounded
# `CARGO_TARGET_DIR` under `~/Library/Caches/spiti-notes-peer-cargo-target`
# (instead of duplicating ~9 GiB `$worktree/target` per worktree) with an explicit
# retention budget (`SPITI_NOTES_PEER_MAX_CACHE_GB`, default 12 GiB).

if [ "${1:-}" != "--_locked-inner" ]; then
    root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
    exec python3 "$root/tools/build_notes_peer.py" "$@"
fi
shift

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
output="$root/build/notes-peer"
products="$CARGO_TARGET_DIR"
generated="$output/generated"
package="$output/NotesPeer"
rm -rf "$output/Headers" "$generated"
mkdir -p \
    "$generated" \
    "$package/Sources/NotesPeer" \
    "$package/Sources/SpitiHost" \
    "$output/Headers"
export CARGO_TARGET_DIR="$products"
export IPHONEOS_DEPLOYMENT_TARGET=17.5
export MACOSX_DEPLOYMENT_TARGET=14.5

# Build spiti-host once (which embeds notes-peer) and generate both Swift UniFFI bindings
# from the single staticlib so Apple targets avoid duplicate Rust runtime symbols and
# duplicate XCFramework modulemap collisions.
cargo rustc --locked -p spiti-host --lib --crate-type cdylib
cargo run --locked -p spiti-host --features bindgen --bin spiti-host-bindgen -- \
    generate "$products/debug/libspiti_host.dylib" --library --language swift --out-dir "$generated"
cargo build --locked -p spiti-host --release --lib --target aarch64-apple-ios
cargo build --locked -p spiti-host --release --lib --target aarch64-apple-ios-sim
cargo build --locked -p spiti-host --release --lib --target aarch64-apple-ios-macabi

cp "$generated/notes_peer.swift" "$package/Sources/NotesPeer/"
cp "$generated/spiti_host.swift" "$package/Sources/SpitiHost/"
cp "$generated/notes_peerFFI.h" "$output/Headers/"
cp "$generated/spiti_hostFFI.h" "$output/Headers/"
{
    cat "$generated/notes_peerFFI.modulemap"
    printf '\n'
    cat "$generated/spiti_hostFFI.modulemap"
    printf '\n'
} > "$output/Headers/module.modulemap"

if [ -d "$package/NotesPeerFFI.xcframework" ]; then
    rm -r "$package/NotesPeerFFI.xcframework"
fi
xcodebuild -create-xcframework \
    -library "$products/aarch64-apple-ios/release/libspiti_host.a" -headers "$output/Headers" \
    -library "$products/aarch64-apple-ios-sim/release/libspiti_host.a" -headers "$output/Headers" \
    -library "$products/aarch64-apple-ios-macabi/release/libspiti_host.a" -headers "$output/Headers" \
    -output "$package/NotesPeerFFI.xcframework"

cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotesPeer",
    platforms: [.iOS("17.5"), .macCatalyst("17.5")],
    products: [
        .library(name: "NotesPeer", targets: ["NotesPeer"]),
        .library(name: "SpitiHost", targets: ["SpitiHost"]),
    ],
    targets: [
        .binaryTarget(name: "notes_peerFFI", path: "NotesPeerFFI.xcframework"),
        .target(
            name: "NotesPeer",
            dependencies: ["notes_peerFFI"],
            linkerSettings: [
                .linkedFramework("Network"), .linkedFramework("SystemConfiguration"),
                .linkedLibrary("resolv")
            ]
        ),
        .target(
            name: "SpitiHost",
            dependencies: ["notes_peerFFI"],
            linkerSettings: [
                .linkedFramework("Network"), .linkedFramework("SystemConfiguration"),
                .linkedLibrary("resolv")
            ]
        ),
    ]
)
SWIFT
