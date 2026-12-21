#!/usr/bin/env python3
"""Canonical M3-admitted entry point for standalone `notes-peer` builds and Cargo tests.

Modes:
  notes-peer-standalone.py [out_dir]             Build standalone NotesPeerFFI.xcframework
  notes-peer-standalone.py --test [cargo args]   Run `cargo test -p notes-peer` in shared target dir

Enforces M3 host build-slot admission (`tools/build_slot.py`) and 40 GiB warm /
60 GiB cold disk headroom before Cargo starts.
"""

from __future__ import annotations

import fcntl
import os
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
TOOLS_DIR = ROOT / "tools"
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from build_slot import enter_build_slot, is_m3_host  # noqa: E402

REQUIRED_WARM_XCFRAMEWORK_ARTIFACTS = (
    "debug/libnotes_peer.dylib",
    "aarch64-apple-ios/release/libnotes_peer.a",
    "aarch64-apple-ios-sim/release/libnotes_peer.a",
    "aarch64-apple-ios-macabi/release/libnotes_peer.a",
)


def default_target_dir() -> pathlib.Path:
    if sys.platform == "darwin":
        base = pathlib.Path.home() / "Library" / "Caches" / "spiti-notes-peer-standalone-cargo-target"
    else:
        xdg = os.environ.get("XDG_CACHE_HOME")
        root = pathlib.Path(xdg) if xdg else (pathlib.Path.home() / ".cache")
        base = root / "spiti-notes-peer-standalone-cargo-target"
    return pathlib.Path(
        os.environ.get("NOTES_PEER_STANDALONE_CARGO_TARGET_DIR", str(base))
    ).expanduser().resolve()


def available_free_bytes(path: pathlib.Path) -> int:
    override = os.environ.get("SPITI_NOTES_PEER_TEST_FREE_BYTES")
    if override is not None:
        return max(0, int(override))
    probe = path if path.exists() else path.parent
    return shutil.disk_usage(probe).free


def is_warm_target(target_dir: pathlib.Path, test_mode: bool) -> bool:
    if test_mode:
        return (target_dir / "debug" / "deps").is_dir()
    for rel in REQUIRED_WARM_XCFRAMEWORK_ARTIFACTS:
        artifact = target_dir / rel
        if not artifact.is_file() or artifact.stat().st_size <= 0:
            return False
    return True


def check_disk_admission(target_dir: pathlib.Path, test_mode: bool, m3: bool) -> int:
    if os.environ.get("SPITI_NOTES_PEER_SKIP_DISK_CHECK", "").strip() in ("1", "true", "yes"):
        return 0
    if not m3:
        return 0
    warm = is_warm_target(target_dir, test_mode)
    required_gb = float(
        os.environ.get("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", "40")
        if warm
        else os.environ.get("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", "60")
    )
    required_bytes = max(0, int(required_gb * (1024 ** 3)))
    avail_bytes = available_free_bytes(target_dir)
    if avail_bytes < required_bytes:
        kind = "warm" if warm else "cold"
        mode = "notes-peer Cargo test" if test_mode else "standalone NotesPeer XCFramework build"
        avail_gb = avail_bytes / (1024 ** 3)
        print(
            f"notes-peer-standalone: refusing {kind} {mode} on M3: "
            f"{avail_gb:.1f} GiB free < {required_gb:g} GiB required on {target_dir.parent} "
            "(set SPITI_NOTES_PEER_SKIP_DISK_CHECK=1 to override).",
            file=sys.stderr,
            flush=True,
        )
        return 2
    return 0


def run_xcframework_build(out_dir: pathlib.Path, env: dict[str, str], dry_run: bool) -> int:
    products = pathlib.Path(env["CARGO_TARGET_DIR"])
    generated = out_dir / "generated"
    package = out_dir / "NotesPeer"
    headers = out_dir / "Headers"

    cmds = [
        ["cargo", "rustc", "--locked", "-p", "notes-peer", "--no-default-features", "--lib", "--crate-type", "cdylib"],
        [
            "cargo", "run", "--locked", "-p", "notes-peer", "--no-default-features",
            "--features", "bindgen", "--bin", "notes-peer-bindgen", "--",
            "generate", str(products / "debug" / "libnotes_peer.dylib"),
            "--library", "--language", "swift", "--out-dir", str(generated),
        ],
        ["cargo", "build", "--locked", "-p", "notes-peer", "--no-default-features", "--release", "--lib", "--target", "aarch64-apple-ios"],
        ["cargo", "build", "--locked", "-p", "notes-peer", "--no-default-features", "--release", "--lib", "--target", "aarch64-apple-ios-sim"],
        ["cargo", "build", "--locked", "-p", "notes-peer", "--no-default-features", "--release", "--lib", "--target", "aarch64-apple-ios-macabi"],
    ]

    if dry_run:
        for cmd in cmds:
            print("DRY-RUN:", " ".join(cmd))
        return 0

    shutil.rmtree(headers, ignore_errors=True)
    shutil.rmtree(generated, ignore_errors=True)
    (package / "Sources" / "NotesPeer").mkdir(parents=True, exist_ok=True)
    generated.mkdir(parents=True, exist_ok=True)
    headers.mkdir(parents=True, exist_ok=True)

    env["IPHONEOS_DEPLOYMENT_TARGET"] = "17.5"
    env["MACOSX_DEPLOYMENT_TARGET"] = "14.5"

    for cmd in cmds:
        res = subprocess.run(cmd, cwd=str(ROOT), env=env)
        if res.returncode != 0:
            return res.returncode

    shutil.copy2(generated / "notes_peer.swift", package / "Sources" / "NotesPeer" / "notes_peer.swift")
    shutil.copy2(generated / "notes_peerFFI.h", headers / "notes_peerFFI.h")
    shutil.copy2(generated / "notes_peerFFI.modulemap", headers / "module.modulemap")

    xcfw = package / "NotesPeerFFI.xcframework"
    shutil.rmtree(xcfw, ignore_errors=True)
    res = subprocess.run(
        [
            "xcodebuild", "-create-xcframework",
            "-library", str(products / "aarch64-apple-ios" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-library", str(products / "aarch64-apple-ios-sim" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-library", str(products / "aarch64-apple-ios-macabi" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-output", str(xcfw),
        ],
        cwd=str(ROOT),
        env=env,
    )
    if res.returncode != 0:
        return res.returncode

    (package / "Package.swift").write_text(
        """// swift-tools-version: 5.9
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
"""
    )
    print(f"Built standalone NotesPeer SwiftPM package at: {package}")
    return 0


def main(argv: list[str], *, admitted: bool = False) -> int:
    args = list(argv)
    dry_run = False
    if "--dry-run" in args:
        dry_run = True
        args.remove("--dry-run")

    test_mode = False
    test_args: list[str] = []
    out_dir = ROOT / "build" / "notes-peer-standalone"

    if args and args[0] == "--test":
        test_mode = True
        test_args = args[1:]
    elif args:
        out_dir = pathlib.Path(args[0]).expanduser().resolve()

    brand_override = os.environ.get("SPITI_NOTES_PEER_TEST_CPU_BRAND")
    m3 = is_m3_host(brand_override)

    target_dir = default_target_dir()
    target_dir.parent.mkdir(parents=True, exist_ok=True)

    # Check disk headroom BEFORE entering build-slot or starting Cargo.
    rc = check_disk_admission(target_dir, test_mode, m3)
    if rc != 0:
        return rc

    if m3 and not admitted and os.environ.get("SPITI_NOTES_PEER_SKIP_BUILD_SLOT", "").strip() not in ("1", "true", "yes"):
        label = "NotesPeer Standalone Test" if test_mode else "NotesPeer Standalone XCFramework"
        return enter_build_slot(
            pathlib.Path(__file__).resolve(),
            label,
            "SPITI_NOTES_PEER_BUILD_SLOT_BIN",
            argv,
        )

    lock_path = target_dir.parent / f"{target_dir.name}.lock"
    lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        target_dir.mkdir(parents=True, exist_ok=True)

        env = os.environ.copy()
        env["CARGO_TARGET_DIR"] = str(target_dir)
        env.setdefault("CARGO_PROFILE_DEV_DEBUG", "0")
        env.setdefault("CARGO_INCREMENTAL", "0")
        if not env.get("CARGO_BUILD_JOBS"):
            cpus = os.cpu_count() or 4
            env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

        if test_mode:
            cmd = ["cargo", "test", "--locked", "-p", "notes-peer", *test_args]
            if dry_run:
                print("DRY-RUN:", " ".join(cmd))
                return 0
            return subprocess.run(cmd, cwd=str(ROOT), env=env).returncode
        return run_xcframework_build(out_dir, env, dry_run)
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(lock_fd)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
