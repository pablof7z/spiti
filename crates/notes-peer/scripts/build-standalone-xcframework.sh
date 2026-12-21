#!/bin/sh
set -eu

# Standalone iOS / iOS Simulator / Mac Catalyst Rust XCFramework builder for
# `notes-peer` without bundled Spiti plugins (`--no-default-features`) and
# without `spiti-host`.
#
# Output: <out-dir>/NotesPeer/ (Package.swift, Sources/NotesPeer/notes_peer.swift,
# NotesPeerFFI.xcframework). Default <out-dir> is `$root/build/notes-peer-standalone`.

if [ "${1:-}" != "--_locked-inner" ]; then
    exec python3 - "$0" "$@" <<'PY'
import fcntl, os, pathlib, sys, subprocess

script = os.path.abspath(sys.argv[1])
extra_args = sys.argv[2:]

default_cache = pathlib.Path.home() / "Library" / "Caches" / "spiti-notes-peer-standalone-cargo-target"
target_dir = pathlib.Path(
    os.environ.get("NOTES_PEER_STANDALONE_CARGO_TARGET_DIR", str(default_cache))
).expanduser().resolve()
lock_path = target_dir.parent / f"{target_dir.name}.lock"
target_dir.parent.mkdir(parents=True, exist_ok=True)

lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
try:
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(f"build-standalone-xcframework.sh: waiting for lock ({lock_path})...", file=sys.stderr, flush=True)
        fcntl.flock(lock_fd, fcntl.LOCK_EX)

    target_dir.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["CARGO_TARGET_DIR"] = str(target_dir)
    env.setdefault("CARGO_PROFILE_DEV_DEBUG", "0")
    env.setdefault("CARGO_INCREMENTAL", "0")
    if not env.get("CARGO_BUILD_JOBS"):
        cpus = os.cpu_count() or 4
        env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

    res = subprocess.run(["/bin/sh", script, "--_locked-inner", *extra_args], env=env)
    sys.exit(res.returncode)
finally:
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
    except OSError:
        pass
    os.close(lock_fd)
PY
fi
shift

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
output="${1:-$root/build/notes-peer-standalone}"
products="$CARGO_TARGET_DIR"
generated="$output/generated"
package="$output/NotesPeer"

rm -rf "$output/Headers" "$generated"
mkdir -p \
    "$generated" \
    "$package/Sources/NotesPeer" \
    "$output/Headers"

export CARGO_TARGET_DIR="$products"
export IPHONEOS_DEPLOYMENT_TARGET=17.5
export MACOSX_DEPLOYMENT_TARGET=14.5

cargo rustc --locked -p notes-peer --no-default-features --lib --crate-type cdylib
cargo run --locked -p notes-peer --no-default-features --features bindgen --bin notes-peer-bindgen -- \
    generate "$products/debug/libnotes_peer.dylib" --library --language swift --out-dir "$generated"

cargo build --locked -p notes-peer --no-default-features --release --lib --target aarch64-apple-ios
cargo build --locked -p notes-peer --no-default-features --release --lib --target aarch64-apple-ios-sim
cargo build --locked -p notes-peer --no-default-features --release --lib --target aarch64-apple-ios-macabi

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
    products: [
        .library(name: "NotesPeer", targets: ["NotesPeer"]),
    ],
    targets: [
        .binaryTarget(name: "notes_peerFFI", path: "NotesPeerFFI.xcframework"),
        .target(
            name: "NotesPeer",
            dependencies: ["notes_peerFFI"],
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("SystemConfiguration"),
                .linkedLibrary("resolv"),
            ]
        ),
    ]
)
SWIFT

echo "Built standalone NotesPeer SwiftPM package at: $package"
