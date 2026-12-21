#!/usr/bin/env python3
"""Manage the shared Cargo target and admission for the mobile NotesPeer build."""

from __future__ import annotations

import fcntl
import os
import pathlib
import shutil
import subprocess
import sys

from build_slot import is_m3_host


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
FRAMEWORK_SCRIPT = REPO_ROOT / "apps" / "ios" / "scripts" / "build-notes-peer.sh"
REQUIRED_WARM_ARTIFACTS = (
    "debug/libspiti_host.dylib",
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
    for rel in REQUIRED_WARM_ARTIFACTS:
        artifact = path / rel
        try:
            if not artifact.is_file() or artifact.stat().st_size <= 0:
                return False
        except OSError:
            return False
    return True


def is_disposable_temp_file(root_path: pathlib.Path, filename: str) -> bool:
    """Return whether a file is a proven unpacked compiler temporary."""
    return root_path.name == "deps" and filename.endswith(".rcgu.o")


def dir_size_bytes(path: pathlib.Path, limit: int, skip_disposable: bool = False) -> int:
    total = 0
    if not path.exists():
        return 0
    for root, dirs, files in os.walk(path):
        if skip_disposable:
            dirs[:] = [directory for directory in dirs if directory != "incremental"]
        root_path = pathlib.Path(root)
        for name in files:
            if skip_disposable and is_disposable_temp_file(root_path, name):
                continue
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


def prune_disposable_temps(path: pathlib.Path) -> None:
    """Prune incremental directories and unpacked rcgu objects only."""
    if not path.exists():
        return
    for root, dirs, files in os.walk(path, topdown=True):
        root_path = pathlib.Path(root)
        if "incremental" in dirs:
            remove_tree(root_path / "incremental")
            dirs.remove("incremental")
        for name in files:
            if is_disposable_temp_file(root_path, name):
                try:
                    (root_path / name).unlink()
                except OSError:
                    pass


def would_reset_for_budget(target_dir: pathlib.Path, max_bytes: int) -> bool:
    if not target_dir.exists():
        return False
    if dir_size_bytes(target_dir, max_bytes) <= max_bytes:
        return False
    return dir_size_bytes(target_dir, max_bytes, skip_disposable=True) > max_bytes


def enforce_budget(
    target_dir: pathlib.Path, max_bytes: int, max_gb: float, phase: str
) -> None:
    if not target_dir.exists() or dir_size_bytes(target_dir, max_bytes) <= max_bytes:
        return
    prune_disposable_temps(target_dir)
    if dir_size_bytes(target_dir, max_bytes) > max_bytes:
        print(
            f"build-notes-peer.sh: shared Cargo target exceeded {max_gb:g} GiB "
            f"({phase}); resetting {target_dir}",
            file=sys.stderr,
            flush=True,
        )
        remove_tree(target_dir)


def main(argv: list[str], *, host_is_m3: bool | None = None) -> int:
    # Production always classifies the physical host. Tests inject the
    # classification through the Python entry point, never the environment.
    m3_host = is_m3_host(None) if host_is_m3 is None else host_is_m3

    if sys.platform == "darwin":
        default_cache = pathlib.Path.home() / "Library" / "Caches" / "spiti-notes-peer-cargo-target"
    else:
        xdg = os.environ.get("XDG_CACHE_HOME")
        base = pathlib.Path(xdg) if xdg else pathlib.Path.home() / ".cache"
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

    default_cold_free_gb = 60.0 if m3_host else 25.0
    try:
        min_cold_free_gb = float(
            os.environ.get("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", str(default_cold_free_gb))
        )
    except ValueError:
        min_cold_free_gb = default_cold_free_gb
    min_cold_free_bytes = max(0, int(min_cold_free_gb * 1024 * 1024 * 1024))

    try:
        min_warm_free_gb = float(os.environ.get("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", "10"))
    except ValueError:
        min_warm_free_gb = 10.0
    min_warm_free_bytes = max(0, int(min_warm_free_gb * 1024 * 1024 * 1024))

    clean_requested = os.environ.get("SPITI_NOTES_PEER_CLEAN", "").strip() in (
        "1", "true", "yes"
    )
    skip_disk_check = os.environ.get("SPITI_NOTES_PEER_SKIP_DISK_CHECK", "").strip() in (
        "1", "true", "yes"
    )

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

        will_reset = clean_requested or would_reset_for_budget(target_dir, max_bytes)
        if not skip_disk_check:
            warm = (not will_reset) and is_warm_target(target_dir)
            required_bytes = min_warm_free_bytes if warm else min_cold_free_bytes
            required_gb = min_warm_free_gb if warm else min_cold_free_gb
            avail_bytes = available_free_bytes(target_dir)
            if avail_bytes < required_bytes:
                kind = "warm" if warm else "cold"
                avail_gb = avail_bytes / (1024**3)
                print(
                    f"build-notes-peer.sh: refusing to start {kind} NotesPeer Cargo build: "
                    f"{avail_gb:.1f} GiB free < {required_gb:g} GiB required on "
                    f"{target_dir.parent} (existing shared target left intact; set "
                    "SPITI_NOTES_PEER_SKIP_DISK_CHECK=1 to override).",
                    file=sys.stderr,
                    flush=True,
                )
                return 2

        if clean_requested:
            remove_tree(target_dir)
        else:
            enforce_budget(target_dir, max_bytes, max_gb, "pre-build")

        target_dir.mkdir(parents=True, exist_ok=True)
        env = os.environ.copy()
        env["CARGO_TARGET_DIR"] = str(target_dir)
        env.setdefault("CARGO_PROFILE_DEV_DEBUG", "0")
        env.setdefault("CARGO_INCREMENTAL", "0")
        if not env.get("CARGO_BUILD_JOBS"):
            cpus = os.cpu_count() or 4
            env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

        result = subprocess.run(
            ["/bin/sh", str(FRAMEWORK_SCRIPT), "--_locked-inner", *argv], env=env
        )
        enforce_budget(target_dir, max_bytes, max_gb, "post-export")
        return result.returncode
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(lock_fd)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
