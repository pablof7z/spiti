#!/usr/bin/env python3
"""Unit tests for apps/ios/scripts/build-notes-peer.sh shared target, lock, and budget."""

from __future__ import annotations

import fcntl
import json
import os
import pathlib
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


from test_bazelw import make_fake_slot


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.run_test_wrapper import load_wrapper


RUN_TEST_WRAPPER = REPO_ROOT / "tools" / "run_test_wrapper.py"
BUILD_SCRIPT = REPO_ROOT / "apps" / "ios" / "scripts" / "build-notes-peer.sh"


def install_stubs(bin_dir: pathlib.Path) -> None:
    cargo = bin_dir / "cargo"
    cargo.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, sys, time

args = sys.argv[1:]
target_dir = pathlib.Path(os.environ["CARGO_TARGET_DIR"])
log_path = os.environ.get("FAKE_LOG")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({
            "tool": "cargo",
            "t": time.monotonic(),
            "args": args,
            "target_dir": str(target_dir),
            "jobs": os.environ.get("CARGO_BUILD_JOBS"),
            "dev_debug": os.environ.get("CARGO_PROFILE_DEV_DEBUG"),
            "incremental": os.environ.get("CARGO_INCREMENTAL"),
        }) + "\\n")

sleep_s = float(os.environ.get("FAKE_SLEEP", "0"))
if sleep_s > 0 and args and args[0] == "rustc":
    time.sleep(sleep_s)

if args and args[0] == "rustc":
    d = target_dir / "debug"
    d.mkdir(parents=True, exist_ok=True)
    (d / "libspiti_host.dylib").write_bytes(b"dylib")
elif args and args[0] == "run":
    out_dir = pathlib.Path(args[args.index("--out-dir") + 1])
    out_dir.mkdir(parents=True, exist_ok=True)
    for name in (
        "notes_peer.swift",
        "spiti_host.swift",
        "notes_peerFFI.h",
        "spiti_hostFFI.h",
        "notes_peerFFI.modulemap",
        "spiti_hostFFI.modulemap",
    ):
        (out_dir / name).write_text(f"// {name}\\n", encoding="utf-8")
elif args and args[0] == "build":
    triple = args[args.index("--target") + 1]
    d = target_dir / triple / "release"
    d.mkdir(parents=True, exist_ok=True)
    (d / "libspiti_host.a").write_bytes(b"a" * int(os.environ.get("FAKE_LIB_BYTES", "16")))
""",
        encoding="utf-8",
    )
    cargo.chmod(cargo.stat().st_mode | stat.S_IXUSR)

    xcodebuild = bin_dir / "xcodebuild"
    xcodebuild.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, sys, time

args = sys.argv[1:]
out = pathlib.Path(args[args.index("-output") + 1])
out.mkdir(parents=True, exist_ok=True)
(out / "Info.plist").write_text("<plist/>", encoding="utf-8")
log_path = os.environ.get("FAKE_LOG")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({"tool": "xcodebuild", "t": time.monotonic(), "output": str(out)}) + "\\n")
""",
        encoding="utf-8",
    )
    xcodebuild.chmod(xcodebuild.stat().st_mode | stat.S_IXUSR)


def make_fake_worktree(base: pathlib.Path, name: str) -> pathlib.Path:
    wt = base / name
    scripts_dir = wt / "apps" / "ios" / "scripts"
    scripts_dir.mkdir(parents=True)
    for script in (BUILD_SCRIPT, BUILD_SCRIPT.with_name("build-notes-peer-framework.sh")):
        shutil.copy2(script, scripts_dir)
    tools_dir = wt / "tools"
    tools_dir.mkdir()
    shutil.copy2(REPO_ROOT / "tools" / "build_slot.py", tools_dir)
    controller = tools_dir / "build_notes_peer_real.py"
    shutil.copy2(REPO_ROOT / "tools" / "build_notes_peer.py", controller)
    (tools_dir / "build_notes_peer.py").write_text(
        f"import os, sys\nos.execv(sys.executable, "
        f"[sys.executable, {str(RUN_TEST_WRAPPER)!r}, {str(controller)!r}, *sys.argv[1:]])\n",
        encoding="utf-8",
    )
    return wt


class BuildNotesPeerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        install_stubs(self.bin_dir)
        self.shared_target = self.root / "shared-target"
        self.fake_slot = make_fake_slot(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["PATH"] = f"{self.bin_dir}:{env.get('PATH', '')}"
        env["SPITI_NOTES_PEER_CARGO_TARGET_DIR"] = str(self.shared_target)
        env["SPITI_TEST_HOST_IS_M3"] = "0"
        env["BUILD_SLOT_STATE_DIR"] = str(self.root / "slot-state")
        env["SPITI_NOTES_PEER_TEST_BUILD_SLOT"] = str(self.fake_slot)
        env["SPITI_NOTES_PEER_TEST_FREE_BYTES"] = str(60 * 1024 * 1024 * 1024)
        env.pop("CARGO_BUILD_JOBS", None)
        env.pop("CARGO_PROFILE_DEV_DEBUG", None)
        env.pop("CARGO_INCREMENTAL", None)
        env.pop("SPITI_NOTES_PEER_CLEAN", None)
        env.pop("SPITI_NOTES_PEER_MAX_CACHE_GB", None)
        env.pop("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", None)
        env.pop("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", None)
        env.pop("SPITI_NOTES_PEER_SKIP_DISK_CHECK", None)
        env.update(extra)
        return env

    def seed_warm_target(self) -> None:
        debug_dir = self.shared_target / "debug"
        debug_dir.mkdir(parents=True, exist_ok=True)
        (debug_dir / "libspiti_host.dylib").write_bytes(b"warm-dylib")
        for triple in ("aarch64-apple-ios", "aarch64-apple-ios-sim", "aarch64-apple-ios-macabi"):
            d = self.shared_target / triple / "release"
            d.mkdir(parents=True, exist_ok=True)
            (d / "libspiti_host.a").write_bytes(b"warm")

    def test_cpu_brand_environment_cannot_bypass_m3_detection(self) -> None:
        module = load_wrapper((REPO_ROOT / "tools" / "build_notes_peer.py"), "_notes_peer_cpu_bypass_test")
        env = self.base_env(
            SPITI_NOTES_PEER_TEST_CPU_BRAND="Apple M1 Pro",
            SPITI_NOTES_PEER_TEST_FREE_BYTES=str(50 * 1024**3),
        )
        with (
            mock.patch.dict(os.environ, env, clear=True),
            mock.patch.object(module, "is_m3_host", return_value=True) as detect,
            mock.patch.object(module, "enter_build_slot", return_value=73) as enter,
        ):
            returncode = module.main([])

        self.assertEqual(returncode, 73)
        detect.assert_called_once_with(None)
        enter.assert_called_once()
        self.assertNotIn("SPITI_NOTES_PEER_TEST_CPU_BRAND", (REPO_ROOT / "tools" / "build_notes_peer.py").read_text())

    def seed_warm_target(self) -> None:
        debug_dir = self.shared_target / "debug"
        debug_dir.mkdir(parents=True, exist_ok=True)
        (debug_dir / "libspiti_host.dylib").write_bytes(b"warm-dylib")
        for triple in ("aarch64-apple-ios", "aarch64-apple-ios-sim", "aarch64-apple-ios-macabi"):
            d = self.shared_target / triple / "release"
            d.mkdir(parents=True, exist_ok=True)
            (d / "libspiti_host.a").write_bytes(b"warm")

    def test_uses_shared_target_never_creates_worktree_target(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        log = self.root / "log.jsonl"
        subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log),
                SPITI_NOTES_PEER_TEST_BUILD_SLOT=str(self.root / "missing-slot"),
            ),
            check=True,
        )
        self.assertFalse((wt / "target").exists(), "Must not create per-worktree target/")
        self.assertTrue((wt / "build/notes-peer/NotesPeer/NotesPeerFFI.xcframework/Info.plist").exists())
        self.assertTrue((wt / "build/notes-peer/NotesPeer/Package.swift").exists())
        entries = [json.loads(line) for line in log.read_text().splitlines()]
        cargo_entries = [e for e in entries if e["tool"] == "cargo"]
        self.assertEqual(len(cargo_entries), 5)
        for e in cargo_entries:
            self.assertEqual(pathlib.Path(e["target_dir"]), self.shared_target.resolve())
            self.assertTrue(int(e["jobs"]) >= 2)

    def test_m3_requires_coordinator_even_when_disk_check_is_disabled(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        log = self.root / "notes-peer.jsonl"
        res = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log),
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_BUILD_SLOT=str(self.root / "missing-slot"),
                SPITI_NOTES_PEER_SKIP_DISK_CHECK="1",
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("could not start build-slot", res.stderr)
        self.assertFalse(self.shared_target.with_suffix(".lock").exists())
        self.assertFalse(self.shared_target.exists())
        self.assertFalse((wt / "build").exists())
        self.assertFalse(log.exists())

    def test_m3_queues_behind_xcode_and_bazel_before_cargo_admission(self) -> None:
        holder_tool = self.bin_dir / "hold-slot"
        holder_tool.write_text(
            """#!/usr/bin/env python3
import os, pathlib, time

pathlib.Path(os.environ["HOLDER_READY"]).touch()
release = pathlib.Path(os.environ["HOLDER_RELEASE"])
for _ in range(500):
    if release.exists():
        break
    time.sleep(0.02)
else:
    raise SystemExit("timed out waiting for fixture release")
""",
            encoding="utf-8",
        )
        holder_tool.chmod(0o755)
        slot = os.environ.get("SPITI_TEST_INSTALLED_BUILD_SLOT", str(self.fake_slot))
        holder_commands = (
            ("xcode-verify", ["build"]),
            ("bazelw", ["build", "//..."]),
        )
        for tool, args in holder_commands:
            with self.subTest(holder=tool):
                wt = make_fake_worktree(self.root, tool)
                self.shared_target = self.root / f"{tool}-cargo-target"
                ready = wt / "holder-ready"
                release = wt / "holder-release"
                log = wt / "notes-peer.jsonl"
                stderr_path = wt / "notes-peer.stderr"
                holder_env = self.base_env(
                    HOLDER_READY=str(ready),
                    HOLDER_RELEASE=str(release),
                    SPITI_XCODEBUILD_BIN=str(holder_tool),
                    SPITI_TEST_HOST_IS_M3="1",
                    SPITI_XCODE_VERIFY_TEST_BUILD_SLOT=slot,
                    SPITI_XCODE_VERIFY_CACHE_DIR=str(wt / "xcode-cache"),
                    SPITI_XCODE_VERIFY_ADMISSION_FORCE="0",
                    SPITI_BAZEL_BIN=str(holder_tool),
                    SPITI_BAZEL_TEST_BUILD_SLOT=slot,
                    SPITI_BAZEL_SKIP_DISK_CHECK="1",
                )
                notes_peer_env = self.base_env(
                    FAKE_LOG=str(log),
                    SPITI_TEST_HOST_IS_M3="1",
                    SPITI_NOTES_PEER_TEST_BUILD_SLOT=slot,
                    SPITI_NOTES_PEER_TEST_FREE_BYTES=str(40 * 1024**3),
                )
                holder = subprocess.Popen(
                    [sys.executable, str(RUN_TEST_WRAPPER), str(REPO_ROOT / "tools" / tool), *args],
                    env=holder_env,
                )
                build = None
                try:
                    self.wait_for(lambda: ready.exists() or holder.poll() is not None, tool)
                    self.assertTrue(ready.exists(), f"{tool} exited with {holder.returncode}")
                    with stderr_path.open("w") as stderr:
                        build = subprocess.Popen(
                            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
                            env=notes_peer_env,
                            stderr=stderr,
                        )
                        self.wait_for(
                            lambda: "build-slot: waiting for" in stderr_path.read_text() or build.poll() is not None,
                            "NotesPeer to queue",
                        )
                        self.assertIn("build-slot: waiting for", stderr_path.read_text())
                        self.assertIsNone(build.poll())
                        self.assertFalse(self.shared_target.with_suffix(".lock").exists())
                        self.assertFalse(log.exists())
                        # Only a warm target fits the disk budget once the slot opens.
                        self.seed_warm_target()
                        release.touch()
                        self.assertEqual(holder.wait(timeout=10), 0)
                        self.assertEqual(build.wait(timeout=10), 0, stderr_path.read_text())
                finally:
                    release.touch()
                    for process in (holder, build):
                        if process is not None and process.poll() is None:
                            process.terminate()
                            process.wait(timeout=10)
                entries = [json.loads(line) for line in log.read_text().splitlines()]
                self.assertEqual([entry["tool"] for entry in entries], ["cargo"] * 5 + ["xcodebuild"])
                self.assertTrue((wt / "build/notes-peer/NotesPeer/Package.swift").is_file())

    def wait_for(self, condition, message: str) -> None:
        deadline = time.monotonic() + 5
        while not condition():
            if time.monotonic() >= deadline:
                self.fail(f"Timed out waiting for {message}")
            time.sleep(0.02)

    def test_cancellation_keeps_admission_until_compiler_exits(self) -> None:
        wt = make_fake_worktree(self.root, "cancel")
        script = str(wt / "apps/ios/scripts/build-notes-peer.sh")
        compiler = self.bin_dir / "rustc-fixture"
        compiler.write_text(
            """#!/usr/bin/env python3
import os, pathlib, signal, time

stopped = pathlib.Path(os.environ["COMPILER_STOPPING"])
def stop(signum, frame):
    stopped.touch()
for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(signum, stop)
pathlib.Path(os.environ["COMPILER_READY"]).touch()
release = pathlib.Path(os.environ["COMPILER_RELEASE"])
for _ in range(500):
    if release.exists():
        break
    time.sleep(0.02)
""",
            encoding="utf-8",
        )
        compiler.chmod(0o755)
        # Cargo's default signal dispositions let it exit while its compiler
        # is still alive. subprocess.run closes the inherited cache lock in
        # the compiler, so this checks the wrapper's own lock lifetime.
        cargo = self.bin_dir / "cargo"
        cargo.write_text(
            "#!/usr/bin/env python3\n"
            "import subprocess\n"
            "subprocess.run(['rustc-fixture'], check=True)\n",
            encoding="utf-8",
        )

        installed = os.environ.get("SPITI_TEST_INSTALLED_BUILD_SLOT")
        hosts = [("Apple M1 Pro", str(self.root / "missing-slot"))]
        if installed:
            hosts.append(("Apple M3 Max", installed))
        for brand, slot in hosts:
            for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
                with self.subTest(brand=brand, signal=sig.name):
                    temp = self.root / f"{brand}-{sig.name}"
                    temp.mkdir()
                    state = temp / "slot"
                    ready, stopping, release = (temp / name for name in ("ready", "stopping", "release"))
                    m3 = slot == installed
                    env = self.base_env(
                        SPITI_TEST_HOST_IS_M3="1" if m3 else "0",
                        SPITI_NOTES_PEER_TEST_BUILD_SLOT=slot,
                        BUILD_SLOT_STATE_DIR=str(state),
                        COMPILER_READY=str(ready),
                        COMPILER_STOPPING=str(stopping),
                        COMPILER_RELEASE=str(release),
                    )
                    build_log = temp / "build.log"
                    with build_log.open("w") as log:
                        build = subprocess.Popen(
                            [script], env=env, start_new_session=True,
                            stdout=log, stderr=subprocess.STDOUT,
                        )
                    lock_paths = [self.shared_target.with_suffix(".lock")]
                    if m3:
                        lock_paths.append(state / "build.lock")
                    try:
                        self.wait_for(ready.exists, "compiler to launch")
                        build.send_signal(sig)
                        self.wait_for(stopping.exists, "compiler to receive cancellation")
                        try:
                            result = build.wait(timeout=0.25)
                        except subprocess.TimeoutExpired:
                            pass
                        else:
                            self.fail(f"Build exited with {result} before the compiler. {build_log.read_text()}")
                        for lock_path in lock_paths:
                            with lock_path.open("r+") as lock:
                                with self.assertRaises(BlockingIOError):
                                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        release.touch()
                        self.assertEqual(build.wait(timeout=5), 128 + sig)
                        for lock_path in lock_paths:
                            with lock_path.open("r+") as lock:
                                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        if m3:
                            self.assertFalse((state / "holder.json").exists())
                    finally:
                        release.touch()
                        if build.poll() is None:
                            build.wait(timeout=5)

    def test_serializes_concurrent_worktrees_including_export(self) -> None:
        wt1 = make_fake_worktree(self.root, "wt1")
        wt2 = make_fake_worktree(self.root, "wt2")
        log1 = self.root / "log1.jsonl"
        log2 = self.root / "log2.jsonl"

        p1 = subprocess.Popen(
            [str(wt1 / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(FAKE_LOG=str(log1), FAKE_SLEEP="0.4"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        time.sleep(0.1)
        p2 = subprocess.Popen(
            [str(wt2 / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(FAKE_LOG=str(log2), FAKE_SLEEP="0.1"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        _, err1 = p1.communicate(timeout=15)
        _, err2 = p2.communicate(timeout=15)
        self.assertEqual(p1.returncode, 0, err1)
        self.assertEqual(p2.returncode, 0, err2)
        self.assertIn("waiting for active Cargo cross-compile lock", err2)

        e1 = [json.loads(l) for l in log1.read_text().splitlines()]
        e2 = [json.loads(l) for l in log2.read_text().splitlines()]
        # WT2 must not start its first cargo step until WT1 finishes xcodebuild export.
        self.assertGreaterEqual(e2[0]["t"], e1[-1]["t"] - 0.02)

    def test_enforces_retention_budget_before_and_after_export(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        self.shared_target.mkdir(parents=True)
        stale = self.shared_target / "stale.bin"
        stale.write_bytes(b"x" * 2048)

        res = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_NOTES_PEER_MAX_CACHE_GB="0.000001",  # ~1 KiB budget
                FAKE_LIB_BYTES="16",
            ),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn("shared Cargo target exceeded", res.stderr)
        self.assertFalse(stale.exists())
        self.assertTrue((wt / "build/notes-peer/NotesPeer/NotesPeerFFI.xcframework/Info.plist").exists())

    def test_refuses_cold_build_when_free_space_below_cold_threshold(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        log = self.root / "log.jsonl"
        res = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log),
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(20 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res.stderr)
        self.assertFalse(log.exists(), "Cargo must not run when cold admission gate fails")

    def test_admits_warm_build_between_warm_and_cold_thresholds_and_refuses_below_warm(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        self.seed_warm_target()

        # 15 GiB free: below cold (25 GiB) but above warm (10 GiB) -> admitted.
        res_ok = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(40 * 1024 * 1024 * 1024)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_ok.returncode, 0, res_ok.stderr)

        # 5 GiB free: below warm (10 GiB) -> refused cleanly.
        log = self.root / "low-warm.jsonl"
        res_low = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log),
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(5 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_low.returncode, 2)
        self.assertIn("refusing to start warm NotesPeer Cargo build", res_low.stderr)
        self.assertFalse(log.exists())

    def test_m3_enforces_60_gib_cold_reserve_while_preserving_warm_and_non_m3(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")

        # M3 with absent target and 55 GiB free -> refused (< 60 GiB).
        log_m3_cold = self.root / "m3-cold.jsonl"
        res_m3 = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log_m3_cold),
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_m3.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_m3.stderr)
        self.assertIn("60 GiB required", res_m3.stderr)
        self.assertFalse(log_m3_cold.exists())

        # Non-M3 (M1) with absent target and 30 GiB free -> admitted (>= 25 GiB).
        res_m1 = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="0",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(30 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_m1.returncode, 0, res_m1.stderr)

        # M3 with a warm target and 40 GiB free -> admitted at the warm floor.
        res_m3_warm = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(40 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_m3_warm.returncode, 0, res_m3_warm.stderr)

    def test_m3_classifies_emptied_or_partial_target_as_cold(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")

        # 1) Empty directory
        self.shared_target.mkdir(parents=True, exist_ok=True)
        res_empty = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_empty.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_empty.stderr)

        # 2) Partial target (missing one triple)
        self.seed_warm_target()
        (self.shared_target / "aarch64-apple-ios-macabi/release/libspiti_host.a").unlink()
        res_partial = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_partial.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_partial.stderr)

        # 3) Zero-byte truncated artifact
        (self.shared_target / "aarch64-apple-ios-macabi/release/libspiti_host.a").write_bytes(b"")
        res_zero = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_zero.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_zero.stderr)

        # 4) Missing debug dylib
        self.seed_warm_target()
        (self.shared_target / "debug/libspiti_host.dylib").unlink()
        res_no_dylib = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_no_dylib.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_no_dylib.stderr)

    def test_m3_rejected_clean_and_oversize_resets_preserve_warm_target(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        self.seed_warm_target()
        marker = self.shared_target / "aarch64-apple-ios/release/libspiti_host.a"

        # Rejected SPITI_NOTES_PEER_CLEAN=1 below 60 GiB leaves warm target intact.
        res_clean = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_NOTES_PEER_CLEAN="1",
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_clean.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_clean.stderr)
        self.assertTrue(marker.is_file(), "Rejected clean reset must not delete warm target")

        # Rejected oversize budget reset below 60 GiB leaves warm target intact.
        (self.shared_target / "large.bin").write_bytes(b"x" * 4096)
        res_oversize = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                SPITI_NOTES_PEER_MAX_CACHE_GB="0.000001",
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(55 * 1024 * 1024 * 1024),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_oversize.returncode, 2)
        self.assertIn("refusing to start cold NotesPeer Cargo build", res_oversize.stderr)
        self.assertTrue(marker.is_file(), "Rejected oversize reset must not delete warm target")

    def test_prunes_only_proven_rcgu_and_incremental_temps_preserving_library_outputs_and_exports(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        self.seed_warm_target()
        deps = self.shared_target / "debug" / "deps"
        deps.mkdir(parents=True, exist_ok=True)
        # Cargo-managed library outputs (must NEVER be pruned by extension).
        keep_archive = deps / "libspiti_host.a"
        keep_rlib = deps / "libloro_internal-abc.rlib"
        keep_archive.write_bytes(b"lib-a")
        keep_rlib.write_bytes(b"lib-rlib")
        # Proven compiler temporaries pushing total size over budget (~2 KiB budget).
        rcgu_temp = deps / "spiti_host-deadbeef.1a2b3c.rcgu.o"
        rcgu_temp.write_bytes(b"o" * 4096)
        inc_temp = self.shared_target / "debug" / "incremental" / "scratch.bin"
        inc_temp.parent.mkdir(parents=True, exist_ok=True)
        inc_temp.write_bytes(b"i" * 4096)

        log = self.root / "temp-prune.jsonl"
        res = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(
                FAKE_LOG=str(log),
                SPITI_NOTES_PEER_MAX_CACHE_GB="0.000002",  # ~2 KiB: over with temps, under without temps
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_NOTES_PEER_TEST_FREE_BYTES=str(49 * 1024 * 1024 * 1024),  # < 60 GiB cold, >= 40 GiB warm
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("resetting", res.stderr)
        self.assertFalse(rcgu_temp.exists(), "Unpacked *.rcgu.o compiler temp must be pruned")
        self.assertFalse(inc_temp.exists(), "incremental/ temp must be pruned")
        self.assertTrue(keep_archive.is_file(), "Cargo-managed debug/deps .a must be preserved")
        self.assertTrue(keep_rlib.is_file(), "Cargo-managed debug/deps .rlib must be preserved")
        self.assertTrue((wt / "build/notes-peer/NotesPeer/NotesPeerFFI.xcframework/Info.plist").exists())

        entries = [json.loads(line) for line in log.read_text().splitlines()]
        cargo_entries = [e for e in entries if e["tool"] == "cargo"]
        self.assertEqual(len(cargo_entries), 5)
        for e in cargo_entries:
            self.assertEqual(e["dev_debug"], "0")
            self.assertEqual(e["incremental"], "0")


if __name__ == "__main__":
    unittest.main()
