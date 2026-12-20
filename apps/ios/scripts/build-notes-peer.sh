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
    exec python3 - "$0" "$@" <<'PY'
import fcntl, os, pathlib, shutil, subprocess, sys, time

script = os.path.abspath(sys.argv[1])
extra_args = sys.argv[2:]

if sys.platform == "darwin":
    default_cache = pathlib.Path.home() / "Library" / "Caches" / "spiti-notes-peer-cargo-target"
else:
    xdg = os.environ.get("XDG_CACHE_HOME")
    base = pathlib.Path(xdg) if xdg else (pathlib.Path.home() / ".cache")
    default_cache = base / "spiti-notes-peer-cargo-target"

target_dir = pathlib.Path(
    os.environ.get("SPITI_NOTES_PEER_CARGO_TARGET_DIR", str(default_cache))
).expanduser().resolve()
lock_path = target_dir.parent / f"{target_dir.name}.lock"

try:
    max_gb = float(os.environ.get("SPITI_NOTES_PEER_MAX_CACHE_GB", "12"))
except ValueError:
    max_gb = 12.0
max_bytes = max(1, int(max_gb * 1024 * 1024 * 1024))

try:
    min_cold_free_gb = float(os.environ.get("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", "25"))
except ValueError:
    min_cold_free_gb = 25.0
min_cold_free_bytes = max(0, int(min_cold_free_gb * 1024 * 1024 * 1024))

try:
    min_warm_free_gb = float(os.environ.get("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", "10"))
except ValueError:
    min_warm_free_gb = 10.0
min_warm_free_bytes = max(0, int(min_warm_free_gb * 1024 * 1024 * 1024))

clean_requested = os.environ.get("SPITI_NOTES_PEER_CLEAN", "").strip() in ("1", "true", "yes")
skip_disk_check = os.environ.get("SPITI_NOTES_PEER_SKIP_DISK_CHECK", "").strip() in ("1", "true", "yes")

REQUIRED_WARM_ARTIFACTS = (
    "aarch64-apple-ios/release/libspiti_host.a",
    "aarch64-apple-ios-sim/release/libspiti_host.a",
    "aarch64-apple-ios-macabi/release/libspiti_host.a",
)


def available_free_bytes(path: pathlib.Path) -> int:
    override = os.environ.get("SPITI_NOTES_PEER_TEST_FREE_BYTES")
    if override is not None:
        return max(0, int(override))
    probe = path if path.exists() else path.parent
    return shutil.disk_usage(probe).free


def is_warm_target(path: pathlib.Path) -> bool:
    return all((path / rel).is_file() for rel in REQUIRED_WARM_ARTIFACTS)


def dir_size_bytes(path: pathlib.Path, limit: int) -> int:
    total = 0
    if not path.exists():
        return 0
    for root, _, files in os.walk(path):
        for name in files:
            try:
                total += os.lstat(os.path.join(root, name)).st_size
                if total > limit:
                    return total
            except OSError:
                continue
    return total


def remove_tree(path: pathlib.Path) -> None:
    if path.exists():
        shutil.rmtree(path, ignore_errors=True)


def enforce_budget(phase: str) -> None:
    if not target_dir.exists():
        return
    if dir_size_bytes(target_dir, max_bytes) <= max_bytes:
        return
    # First prune incremental caches to try staying within budget without a full cold wipe.
    for inc in target_dir.glob("**/incremental"):
        remove_tree(inc)
    if dir_size_bytes(target_dir, max_bytes) > max_bytes:
        print(
            f"build-notes-peer.sh: shared Cargo target exceeded {max_gb:g} GiB ({phase}); resetting {target_dir}",
            file=sys.stderr,
            flush=True,
        )
        remove_tree(target_dir)


target_dir.parent.mkdir(parents=True, exist_ok=True)
lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
try:
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(
            f"build-notes-peer.sh: waiting for active Cargo cross-compile lock ({lock_path})...",
            file=sys.stderr,
            flush=True,
        )
        fcntl.flock(lock_fd, fcntl.LOCK_EX)

    if clean_requested:
        remove_tree(target_dir)
    else:
        enforce_budget("pre-build")

    if not skip_disk_check:
        warm = is_warm_target(target_dir)
        required_bytes = min_warm_free_bytes if warm else min_cold_free_bytes
        required_gb = min_warm_free_gb if warm else min_cold_free_gb
        avail_bytes = available_free_bytes(target_dir)
        if avail_bytes < required_bytes:
            kind = "warm" if warm else "cold"
            avail_gb = avail_bytes / (1024 ** 3)
            print(
                f"build-notes-peer.sh: refusing to start {kind} NotesPeer Cargo build: "
                f"{avail_gb:.1f} GiB free < {required_gb:g} GiB required on {target_dir.parent} "
                f"(set SPITI_NOTES_PEER_SKIP_DISK_CHECK=1 to override).",
                file=sys.stderr,
                flush=True,
            )
            sys.exit(2)

    target_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["CARGO_TARGET_DIR"] = str(target_dir)
    if not env.get("CARGO_BUILD_JOBS"):
        cpus = os.cpu_count() or 4
        env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

    res = subprocess.run(["/bin/sh", script, "--_locked-inner", *extra_args], env=env)
    enforce_budget("post-export")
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
