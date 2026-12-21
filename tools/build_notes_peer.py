"""Manage host and Cargo cache admission for the iOS NotesPeer framework build."""

from __future__ import annotations

import contextlib
import fcntl
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import time

from build_slot import M3_MIN_WARM_FREE_GIB, enter_build_slot, is_m3_host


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
    """Proven compiler temporaries only (never Cargo-managed .a/.rlib/.dylib/.rmeta outputs)."""
    return root_path.name == "deps" and filename.endswith(".rcgu.o")


def dir_size_bytes(path: pathlib.Path, limit: int, skip_disposable: bool = False) -> int:
    total = 0
    if not path.exists():
        return 0
    for root, dirs, files in os.walk(path):
        if skip_disposable:
            dirs[:] = [d for d in dirs if d != "incremental"]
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
    """Prune only proven compiler temporaries (**/incremental dirs and **/deps/*.rcgu.o).
    Preserves all Cargo-managed library outputs (.a, .rlib, .dylib, .rmeta) and warm artifacts."""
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


def enforce_budget(target_dir: pathlib.Path, max_bytes: int, max_gb: float, phase: str) -> None:
    if not target_dir.exists():
        return
    if dir_size_bytes(target_dir, max_bytes) <= max_bytes:
        return
    # First prune proven compiler temporaries (incremental caches + unpacked *.rcgu.o)
    # using the same classification as admission, without touching Cargo library outputs.
    prune_disposable_temps(target_dir)
    if dir_size_bytes(target_dir, max_bytes) > max_bytes:
        print(
            f"build-notes-peer.sh: shared Cargo target exceeded {max_gb:g} GiB ({phase}); resetting {target_dir}",
            file=sys.stderr,
            flush=True,
        )
        remove_tree(target_dir)


def has_controlling_terminal() -> bool:
    try:
        fd = os.open("/dev/tty", os.O_RDONLY)
    except OSError:
        return False
    os.close(fd)
    return True


def wait_for_build_group(group: int) -> None:
    # The framework shell can exit before a compiler in its process group.
    # Run ps outside that group and skip zombies, which have already exited.
    worker = str(os.getpid())
    group_id = str(group)
    while True:
        processes = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=,pgid=,stat="],
            start_new_session=True,
            text=True,
        )
        if not any(
            pgid == group_id and pid != worker and not status.startswith("Z")
            for pid, pgid, status in (row.split() for row in processes.splitlines())
        ):
            return
        time.sleep(0.1)


def run_framework(command: list[str], env: dict[str, str], lock_fd: int, *, admitted: bool) -> int:
    # Build Slot and interactive shells put the worker in its own job group.
    # Keep that group (and the controlling terminal) for Cargo and xcodebuild.
    # Headless non-M3 callers may share a group with unrelated processes.
    pgid = os.getpgrp()
    group = pgid if pgid == os.getpid() else None
    private_session = group is None and not has_controlling_terminal()
    coordinator_signals_group = admitted and group is not None
    child = None
    interrupted = None
    forwarded = False

    def forward_interrupt() -> None:
        nonlocal forwarded
        if interrupted is None or child is None or forwarded:
            return
        forwarded = True
        with contextlib.suppress(ProcessLookupError):
            if group is not None:
                os.killpg(group, interrupted)
            elif child.returncode is None:
                os.kill(child.pid, interrupted)

    def interrupt(signum: int, _frame: object) -> None:
        nonlocal interrupted
        if interrupted is None:
            interrupted = signum
            # Build Slot already forwarded this signal to the foreground job.
            if not coordinator_signals_group:
                forward_interrupt()

    with contextlib.ExitStack() as cleanup:
        for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            previous = signal.signal(signum, interrupt)
            cleanup.callback(signal.signal, signum, previous)
        if interrupted is not None:
            return 128 + interrupted

        inherited = (lock_fd,)
        read_end = write_end = None
        if group is None and not private_session:
            # With job control disabled, the foreground group can also contain
            # the calling shell. Track the framework's inherited writer instead.
            read_end, write_end = os.pipe()
            cleanup.callback(os.close, read_end)
            inherited += (write_end,)

        try:
            running = subprocess.Popen(
                command, env=env, start_new_session=private_session, pass_fds=inherited,
            )
        finally:
            if write_end is not None:
                os.close(write_end)

        # A signal received during launch could predate the framework process.
        interrupted_during_launch = interrupted is not None
        if private_session:
            group = running.pid
        child = running
        if interrupted_during_launch or not coordinator_signals_group:
            forward_interrupt()
        result = child.wait()
        if group is not None:
            wait_for_build_group(group)
        elif read_end is not None:
            os.read(read_end, 1)
        if interrupted is not None:
            return 128 + interrupted
        return 128 - result if result < 0 else result


def main(
    argv: list[str], *, admitted: bool = False, host_is_m3: bool | None = None
) -> int:
    m3_host = admitted or (is_m3_host(None) if host_is_m3 is None else host_is_m3)
    script = pathlib.Path(__file__).resolve()
    if m3_host and not admitted:
        return enter_build_slot(script, "Household NotesPeer", "SPITI_NOTES_PEER_TEST_BUILD_SLOT", argv)

    framework_script = script.parent.parent / "apps/ios/scripts/build-notes-peer-framework.sh"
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

    default_cold_free_gb = 60.0 if m3_host else 25.0
    try:
        min_cold_free_gb = float(os.environ.get("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", str(default_cold_free_gb)))
    except ValueError:
        min_cold_free_gb = default_cold_free_gb
    min_cold_free_bytes = max(0, int(min_cold_free_gb * 1024 * 1024 * 1024))

    min_warm_free_gb = M3_MIN_WARM_FREE_GIB
    if not m3_host:
        try:
            min_warm_free_gb = float(os.environ.get("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", "10"))
        except ValueError:
            min_warm_free_gb = 10.0
    min_warm_free_bytes = max(0, int(min_warm_free_gb * 1024 * 1024 * 1024))

    clean_requested = os.environ.get("SPITI_NOTES_PEER_CLEAN", "").strip() in ("1", "true", "yes")
    skip_disk_check = os.environ.get("SPITI_NOTES_PEER_SKIP_DISK_CHECK", "").strip() in ("1", "true", "yes")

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
                avail_gb = avail_bytes / (1024 ** 3)
                print(
                    f"build-notes-peer.sh: refusing to start {kind} NotesPeer Cargo build: "
                    f"{avail_gb:.1f} GiB free < {required_gb:g} GiB required on {target_dir.parent} "
                    "Existing shared target left intact. Free disk space, use M1, or set "
                    "SPITI_NOTES_PEER_SKIP_DISK_CHECK=1 to override.",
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
        # UniFFI bindgen reads symbol metadata from debug/libspiti_host.dylib, not DWARF;
        # disabling dev debuginfo and incremental avoids gigabytes of unpacked *.rcgu.o files.
        env.setdefault("CARGO_PROFILE_DEV_DEBUG", "0")
        env.setdefault("CARGO_INCREMENTAL", "0")
        if not env.get("CARGO_BUILD_JOBS"):
            cpus = os.cpu_count() or 4
            env["CARGO_BUILD_JOBS"] = str(min(8, max(2, cpus - 4)))

        result = run_framework(
            ["/bin/sh", str(framework_script), *argv], env, lock_fd, admitted=admitted,
        )
        enforce_budget(target_dir, max_bytes, max_gb, "post-export")
        return result
    finally:
        # Inherited copies keep the cache locked if this process is killed.
        os.close(lock_fd)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
