#!/usr/bin/env python3
"""Canonical M3-admitted entry point for standalone `notes-peer` XCFramework builds and Bazel tests.

Usage:
  notes-peer-standalone.py [--dry-run] [out_dir]
  notes-peer-standalone.py [--dry-run] --test [Bazel test args...]

Enforces M3 host build-slot admission (`tools/build_slot.py`), target-dir `flock`,
and 40 GiB warm / 60 GiB cold disk headroom before Cargo starts.
"""

from __future__ import annotations

import fcntl
import math
import os
import pathlib
import signal
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[3]
TOOLS_DIR = ROOT / "tools"
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from build_slot import M3_MIN_WARM_FREE_GIB, enter_build_slot, is_m3_host  # noqa: E402

REQUIRED_WARM_XCFRAMEWORK_ARTIFACTS = (
    "debug/libnotes_peer.dylib",
    "aarch64-apple-ios/release/libnotes_peer.a",
    "aarch64-apple-ios-sim/release/libnotes_peer.a",
    "aarch64-apple-ios-macabi/release/libnotes_peer.a",
)
FORWARDED_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT)


def usage() -> str:
    return (
        "Usage:\n"
        "  build-standalone-xcframework.sh [--dry-run] [out_dir]\n"
        "  build-standalone-xcframework.sh [--dry-run] --test [Bazel test args...]\n"
    )


def default_target_dir() -> pathlib.Path:
    override = os.environ.get("NOTES_PEER_STANDALONE_CARGO_TARGET_DIR", "").strip()
    if override:
        return pathlib.Path(override).expanduser().resolve()
    if sys.platform == "darwin":
        base = pathlib.Path.home() / "Library" / "Caches" / "spiti-notes-peer-standalone-cargo-target"
    else:
        xdg = os.environ.get("XDG_CACHE_HOME", "").strip()
        root = pathlib.Path(xdg) if xdg else (pathlib.Path.home() / ".cache")
        base = root / "spiti-notes-peer-standalone-cargo-target"
    return base.expanduser().resolve()


def existing_ancestor(path: pathlib.Path) -> pathlib.Path:
    probe = path
    while not probe.exists() and probe.parent != probe:
        probe = probe.parent
    return probe


def parse_positive_gb(env_name: str, default_gb: float) -> float:
    raw = os.environ.get(env_name)
    if raw is None:
        return default_gb
    text = raw.strip()
    if not text:
        raise ValueError(f"{env_name} must be a positive number (got empty value)")
    try:
        val = float(text)
    except ValueError as exc:
        raise ValueError(f"{env_name} must be a positive number (got {raw!r})") from exc
    if not math.isfinite(val) or val <= 0.0:
        raise ValueError(f"{env_name} must be a finite positive number (got {raw!r})")
    return val


def available_free_bytes(path: pathlib.Path) -> int:
    raw = os.environ.get("SPITI_NOTES_PEER_TEST_FREE_BYTES")
    if raw is not None:
        text = raw.strip()
        if not text:
            raise ValueError("SPITI_NOTES_PEER_TEST_FREE_BYTES must be a non-negative integer")
        try:
            val = int(text)
        except ValueError as exc:
            raise ValueError(
                f"SPITI_NOTES_PEER_TEST_FREE_BYTES must be a non-negative integer (got {raw!r})"
            ) from exc
        if val < 0:
            raise ValueError(
                f"SPITI_NOTES_PEER_TEST_FREE_BYTES must be a non-negative integer (got {raw!r})"
            )
        return val
    return shutil.disk_usage(existing_ancestor(path)).free


def is_warm_target(target_dir: pathlib.Path) -> bool:
    for rel in REQUIRED_WARM_XCFRAMEWORK_ARTIFACTS:
        artifact = target_dir / rel
        try:
            if not artifact.is_file() or artifact.stat().st_size <= 0:
                return False
        except OSError:
            return False
    return True


def wait_for_process_group_exit(process_group: int) -> None:
    """Wait until every descendant in a supervised tool's process group has exited."""
    while True:
        try:
            os.killpg(process_group, 0)
        except ProcessLookupError:
            return
        except PermissionError:
            # The group still exists even if a changed credential prevents signalling it.
            pass
        time.sleep(0.01)


def run_supervised(command: list[str], env: dict[str, str]) -> int:
    """Forward termination to a private process group and retain admission until it drains."""
    own_group = not bool(os.environ.get("WORKLOAD_QUEUE_JOB"))
    process: subprocess.Popen[bytes] | None = None
    process_group: int | None = None
    interrupted_by: int | None = None

    def forward(signum: int, _frame: object) -> None:
        nonlocal interrupted_by
        if interrupted_by is None:
            interrupted_by = signum
        if process_group is not None:
            try:
                os.killpg(process_group, signum)
            except ProcessLookupError:
                pass
        elif process is not None:
            try:
                process.send_signal(signum)
            except ProcessLookupError:
                pass

    previous_handlers = {signum: signal.getsignal(signum) for signum in FORWARDED_SIGNALS}
    for signum in FORWARDED_SIGNALS:
        signal.signal(signum, forward)

    try:
        try:
            process = subprocess.Popen(
                command,
                cwd=str(ROOT),
                env=env,
                start_new_session=own_group,
            )
        except FileNotFoundError:
            print(
                f"notes-peer-standalone: {command[0]}: command not found",
                file=sys.stderr,
                flush=True,
            )
            return 127
        process_group = process.pid if own_group else None
        if interrupted_by is not None:
            forward(interrupted_by, None)
        returncode = process.wait()
        if process_group is not None:
            wait_for_process_group_exit(process_group)
    finally:
        for signum, handler in previous_handlers.items():
            signal.signal(signum, handler)

    if interrupted_by is not None:
        return 128 + interrupted_by
    return 128 - returncode if returncode < 0 else returncode


def check_disk_admission(target_dir: pathlib.Path, m3: bool) -> int:
    if os.environ.get("SPITI_NOTES_PEER_SKIP_DISK_CHECK", "").strip() in ("1", "true", "yes"):
        return 0
    if not m3:
        return 0
    try:
        warm = is_warm_target(target_dir)
        required_gb = (
            parse_positive_gb("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", M3_MIN_WARM_FREE_GIB)
            if warm
            else parse_positive_gb("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", 60.0)
        )
        required_bytes = int(required_gb * (1024 ** 3))
        avail_bytes = available_free_bytes(target_dir)
    except ValueError as err:
        print(f"notes-peer-standalone: invalid admission config: {err}", file=sys.stderr, flush=True)
        return 2

    if avail_bytes < required_bytes:
        kind = "warm" if warm else "cold"
        avail_gb = avail_bytes / (1024 ** 3)
        print(
            f"notes-peer-standalone: refusing {kind} standalone NotesPeer XCFramework build on M3: "
            f"{avail_gb:.1f} GiB free < {required_gb:g} GiB required on {existing_ancestor(target_dir)} "
            "(set SPITI_NOTES_PEER_SKIP_DISK_CHECK=1 to override).",
            file=sys.stderr,
            flush=True,
        )
        return 2
    return 0


def parse_cli(argv: list[str]) -> tuple[bool, pathlib.Path | None, list[str]]:
    dry_run = False
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok in ("-h", "--help"):
            print(usage(), end="")
            raise SystemExit(0)
        if tok == "--dry-run":
            dry_run = True
            i += 1
            continue
        if tok == "--test":
            test_args = argv[i + 1 :]
            if test_args[:1] == ["--dry-run"]:
                dry_run = True
                test_args = test_args[1:]
            return dry_run, None, test_args
        if tok.startswith("-"):
            raise ValueError(f"unknown option {tok!r}\n{usage()}")
        # Positional out_dir for XCFramework build mode: reject trailing args (including --test).
        if i + 1 < len(argv):
            raise ValueError(f"unexpected argument {argv[i + 1]!r} after out_dir\n{usage()}")
        out_dir = pathlib.Path(tok).expanduser()
        if not out_dir.is_absolute():
            out_dir = ROOT / out_dir
        return dry_run, out_dir.resolve(), []
    return dry_run, ROOT / "build" / "notes-peer-standalone", []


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
        returncode = run_supervised(cmd, env)
        if returncode != 0:
            return returncode

    shutil.copy2(generated / "notes_peer.swift", package / "Sources" / "NotesPeer" / "notes_peer.swift")
    shutil.copy2(generated / "notes_peerFFI.h", headers / "notes_peerFFI.h")
    shutil.copy2(generated / "notes_peerFFI.modulemap", headers / "module.modulemap")

    xcfw = package / "NotesPeerFFI.xcframework"
    shutil.rmtree(xcfw, ignore_errors=True)
    returncode = run_supervised(
        [
            "xcodebuild", "-create-xcframework",
            "-library", str(products / "aarch64-apple-ios" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-library", str(products / "aarch64-apple-ios-sim" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-library", str(products / "aarch64-apple-ios-macabi" / "release" / "libnotes_peer.a"), "-headers", str(headers),
            "-output", str(xcfw),
        ],
        env,
    )
    if returncode != 0:
        return returncode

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


def main(
    argv: list[str], *, admitted: bool = False, host_is_m3: bool | None = None
) -> int:
    try:
        dry_run, out_dir, test_args = parse_cli(argv)
    except ValueError as err:
        print(f"notes-peer-standalone: {err}", file=sys.stderr, flush=True)
        return 2

    if out_dir is None:
        command = [str(ROOT / "tools" / "bazelw"), "test", "//crates/notes-peer/...", *test_args]
        if dry_run:
            print("DRY-RUN:", " ".join(command))
            return 0
        os.execv(command[0], command)

    # Production always detects the physical host. Tests inject this value through
    # the Python entry point so no environment variable can bypass M3 admission.
    m3 = admitted or (is_m3_host(None) if host_is_m3 is None else host_is_m3)

    # Enter M3 host build-slot first (no env bypass) so waiters queue behind holders
    # that may warm the cache or free space, and disk admission runs under the slot.
    if m3 and not admitted:
        return enter_build_slot(
            pathlib.Path(__file__).resolve(),
            "NotesPeer Standalone XCFramework",
            "SPITI_NOTES_PEER_BUILD_SLOT_BIN",
            argv,
        )

    target_dir = default_target_dir()

    # Check disk headroom BEFORE creating target_dir.parent on disk.
    rc = check_disk_admission(target_dir, m3)
    if rc != 0:
        return rc

    target_dir.parent.mkdir(parents=True, exist_ok=True)
    lock_path = target_dir.parent / f"{target_dir.name}.lock"
    lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(
                f"build-standalone-xcframework.sh: waiting for lock ({lock_path})...",
                file=sys.stderr,
                flush=True,
            )
            fcntl.flock(lock_fd, fcntl.LOCK_EX)

        # Re-check disk headroom & warm/cold status AFTER acquiring flock to prevent TOCTOU.
        rc = check_disk_admission(target_dir, m3)
        if rc != 0:
            return rc

        target_dir.mkdir(parents=True, exist_ok=True)

        env = os.environ.copy()
        env["CARGO_TARGET_DIR"] = str(target_dir)
        env.setdefault("CARGO_PROFILE_DEV_DEBUG", "0")
        env.setdefault("CARGO_INCREMENTAL", "0")
        if not env.get("CARGO_BUILD_JOBS"):
            cpus = os.cpu_count() or 4
            env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

        return run_xcframework_build(out_dir, env, dry_run)
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(lock_fd)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
