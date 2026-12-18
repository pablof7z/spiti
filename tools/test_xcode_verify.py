#!/usr/bin/env python3
"""Unit tests for tools/xcode-verify queue, warm slot, and flag management."""

from __future__ import annotations

import json
import os
import pathlib
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
XCODE_VERIFY = REPO_ROOT / "tools" / "xcode-verify"


def make_fake_xcodebuild(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "fake-xcodebuild.py"
    script.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, sys, time

args = sys.argv[1:]
mode = os.environ.get("FAKE_MODE", "record")
record_path = os.environ.get("FAKE_RECORD")

start = time.monotonic()
if mode == "sleep":
    time.sleep(float(os.environ.get("FAKE_SLEEP", "0.4")))
end = time.monotonic()

if record_path:
    pathlib.Path(record_path).write_text(json.dumps({
        "args": args,
        "start": start,
        "end": end,
        "pid": os.getpid(),
    }))
""",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    return script


class XcodeVerifyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = pathlib.Path(self.tmp.name)
        self.cache_dir = self.tmp_path / "cache"
        self.fake_bin = make_fake_xcodebuild(self.tmp_path)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["SPITI_XCODEBUILD_BIN"] = str(self.fake_bin)
        env["SPITI_XCODE_VERIFY_CACHE_DIR"] = str(self.cache_dir)
        env.pop("SPITI_XCODE_VERIFY_CLEAN", None)
        env.pop("SPITI_XCODE_VERIFY_JOBS", None)
        env.update(extra)
        return env

    def test_injects_warm_slot_spm_jobs_and_no_index_store(self) -> None:
        rec = self.tmp_path / "rec.json"
        res = subprocess.run(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti"],
            env=self.base_env(FAKE_RECORD=str(rec), SPITI_XCODE_VERIFY_JOBS="6"),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        args = json.loads(rec.read_text())["args"]
        self.assertIn("-derivedDataPath", args)
        dd_idx = args.index("-derivedDataPath")
        self.assertEqual(pathlib.Path(args[dd_idx + 1]), self.cache_dir.resolve() / "slot-0")
        self.assertIn("-clonedSourcePackagesDirPath", args)
        spm_idx = args.index("-clonedSourcePackagesDirPath")
        self.assertEqual(pathlib.Path(args[spm_idx + 1]), self.cache_dir.resolve() / "spm")
        self.assertIn("-jobs", args)
        self.assertEqual(args[args.index("-jobs") + 1], "6")
        self.assertIn("COMPILER_INDEX_STORE_ENABLE=NO", args)
        # Warm slot persists after run.
        self.assertTrue((self.cache_dir / "slot-0").is_dir())

    def test_respects_explicit_jobs_and_index_setting(self) -> None:
        rec = self.tmp_path / "rec.json"
        subprocess.run(
            [str(XCODE_VERIFY), "build", "-jobs", "3", "COMPILER_INDEX_STORE_ENABLE=YES"],
            env=self.base_env(FAKE_RECORD=str(rec)),
            check=True,
        )
        args = json.loads(rec.read_text())["args"]
        self.assertEqual(args.count("-jobs"), 1)
        self.assertEqual(args[args.index("-jobs") + 1], "3")
        self.assertIn("COMPILER_INDEX_STORE_ENABLE=YES", args)
        self.assertNotIn("COMPILER_INDEX_STORE_ENABLE=NO", args)

    def test_serializes_concurrent_runs_without_overlap(self) -> None:
        rec1 = self.tmp_path / "rec1.json"
        rec2 = self.tmp_path / "rec2.json"
        p1 = subprocess.Popen(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti"],
            env=self.base_env(FAKE_MODE="sleep", FAKE_SLEEP="0.5", FAKE_RECORD=str(rec1)),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        time.sleep(0.1)
        p2 = subprocess.Popen(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti"],
            env=self.base_env(FAKE_MODE="sleep", FAKE_SLEEP="0.2", FAKE_RECORD=str(rec2)),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        _, err1 = p1.communicate(timeout=10)
        _, err2 = p2.communicate(timeout=10)
        self.assertEqual(p1.returncode, 0, err1)
        self.assertEqual(p2.returncode, 0, err2)
        self.assertIn("waiting for active Xcode build slot", err2)
        d1 = json.loads(rec1.read_text())
        d2 = json.loads(rec2.read_text())
        self.assertGreaterEqual(d2["start"], d1["end"] - 0.02)

    def test_clean_wipes_warm_slot_but_preserves_spm(self) -> None:
        slot = self.cache_dir / "slot-0"
        spm = self.cache_dir / "spm"
        slot.mkdir(parents=True)
        spm.mkdir(parents=True)
        (slot / "stale.txt").write_text("stale")
        (spm / "keep.txt").write_text("keep")

        subprocess.run(
            [str(XCODE_VERIFY), "--clean", "build"],
            env=self.base_env(),
            check=True,
        )
        self.assertFalse((slot / "stale.txt").exists())
        self.assertTrue((spm / "keep.txt").exists())

    def test_sigint_releases_lock_for_next_run(self) -> None:
        p1 = subprocess.Popen(
            [str(XCODE_VERIFY), "test"],
            env=self.base_env(FAKE_MODE="sleep", FAKE_SLEEP="5.0"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        time.sleep(0.15)
        p1.send_signal(signal.SIGINT)
        p1.wait(timeout=5)
        self.assertEqual(p1.returncode, 128 + signal.SIGINT)

        rec = self.tmp_path / "after-sigint.json"
        res = subprocess.run(
            [str(XCODE_VERIFY), "build"],
            env=self.base_env(FAKE_RECORD=str(rec)),
            timeout=5,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        self.assertTrue(rec.exists())


if __name__ == "__main__":
    unittest.main()
