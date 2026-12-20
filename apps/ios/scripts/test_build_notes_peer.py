#!/usr/bin/env python3
"""Unit tests for apps/ios/scripts/build-notes-peer.sh shared target, lock, and budget."""

from __future__ import annotations

import json
import os
import pathlib
import shutil
import stat
import subprocess
import tempfile
import time
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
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
    dst = scripts_dir / "build-notes-peer.sh"
    shutil.copy2(BUILD_SCRIPT, dst)
    dst.chmod(dst.stat().st_mode | stat.S_IXUSR)
    return wt


class BuildNotesPeerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        install_stubs(self.bin_dir)
        self.shared_target = self.root / "shared-target"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["PATH"] = f"{self.bin_dir}:{env.get('PATH', '')}"
        env["SPITI_NOTES_PEER_CARGO_TARGET_DIR"] = str(self.shared_target)
        env["SPITI_NOTES_PEER_TEST_FREE_BYTES"] = str(60 * 1024 * 1024 * 1024)
        env.pop("CARGO_BUILD_JOBS", None)
        env.pop("SPITI_NOTES_PEER_CLEAN", None)
        env.pop("SPITI_NOTES_PEER_MAX_CACHE_GB", None)
        env.pop("SPITI_NOTES_PEER_MIN_COLD_FREE_GB", None)
        env.pop("SPITI_NOTES_PEER_MIN_WARM_FREE_GB", None)
        env.pop("SPITI_NOTES_PEER_SKIP_DISK_CHECK", None)
        env.update(extra)
        return env

    def test_uses_shared_target_never_creates_worktree_target(self) -> None:
        wt = make_fake_worktree(self.root, "wt1")
        log = self.root / "log.jsonl"
        subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(FAKE_LOG=str(log)),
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
        # Seed warm artifacts (all 3 release staticlibs present).
        for triple in ("aarch64-apple-ios", "aarch64-apple-ios-sim", "aarch64-apple-ios-macabi"):
            d = self.shared_target / triple / "release"
            d.mkdir(parents=True, exist_ok=True)
            (d / "libspiti_host.a").write_bytes(b"warm")

        # 15 GiB free: below cold (25 GiB) but above warm (10 GiB) -> admitted.
        res_ok = subprocess.run(
            [str(wt / "apps/ios/scripts/build-notes-peer.sh")],
            env=self.base_env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(15 * 1024 * 1024 * 1024)),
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


if __name__ == "__main__":
    unittest.main()
