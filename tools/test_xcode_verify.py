#!/usr/bin/env python3
"""Unit tests for tools/xcode-verify queue, warm slot, export, and log pruning."""

from __future__ import annotations

import json
import os
import pathlib
import signal
import stat
import subprocess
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

dd = None
if "-derivedDataPath" in args:
    dd = pathlib.Path(args[args.index("-derivedDataPath") + 1])

if dd is not None:
    if os.environ.get("FAKE_CREATE_LOGS") == "1":
        log_dir = dd / "Logs" / "Test" / "fake.xcresult"
        log_dir.mkdir(parents=True, exist_ok=True)
        (log_dir / "data.bin").write_text("unretained-log")
    if os.environ.get("FAKE_CREATE_PRODUCT") == "1":
        app = dd / "Build" / "Products" / "Release-maccatalyst" / "Spiti.app" / "Contents" / "MacOS"
        app.mkdir(parents=True, exist_ok=True)
        (app / "Spiti").write_text("binary-payload")
        (dd / "Build" / "Products" / "SpitiUIReview.xctestrun").write_text("xctestrun-payload")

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
        env["SPITI_XCODE_VERIFY_ADMISSION_FORCE"] = "0"
        env.pop("SPITI_XCODE_VERIFY_CLEAN", None)
        env.pop("SPITI_XCODE_VERIFY_JOBS", None)
        env.pop("SPITI_XCODE_VERIFY_MAX_CACHE_GB", None)
        env.pop("SPITI_XCODE_VERIFY_MIN_COLD_FREE_GB", None)
        env.pop("SPITI_XCODE_VERIFY_SKIP_DISK_CHECK", None)
        env.pop("SPITI_XCODE_VERIFY_TEST_CPU_BRAND", None)
        env.pop("SPITI_XCODE_VERIFY_TEST_FREE_BYTES", None)
        env.update(extra)
        return env

    def m3_env(self, free_gb: float, cpu_brand: str = "Apple M3 Max", **extra: str) -> dict[str, str]:
        env = self.base_env(
            SPITI_XCODE_VERIFY_TEST_CPU_BRAND=cpu_brand,
            SPITI_XCODE_VERIFY_TEST_FREE_BYTES=str(int(free_gb * 1024 * 1024 * 1024)),
            **extra,
        )
        env.pop("SPITI_XCODE_VERIFY_ADMISSION_FORCE", None)
        return env

    def seed_warm_slice(self, slice_name: str) -> pathlib.Path:
        slot = self.cache_dir / "slot-0"
        app = slot / "Build" / "Products" / slice_name / "Spiti.app"
        inter = slot / "Build" / "Intermediates.noindex" / "Spiti.build" / slice_name / "Spiti.build"
        app.mkdir(parents=True, exist_ok=True)
        inter.mkdir(parents=True, exist_ok=True)
        (app / "marker.txt").write_text(f"warm-{slice_name}")
        (inter / "state.bin").write_text("inter")
        return slot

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

    def test_prunes_unretained_slot_logs_after_run(self) -> None:
        subprocess.run(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti"],
            env=self.base_env(FAKE_CREATE_LOGS="1"),
            check=True,
        )
        self.assertFalse((self.cache_dir / "slot-0" / "Logs").exists())

    def test_export_product_clones_app_and_full_products_under_lock(self) -> None:
        exported_app = self.tmp_path / "out" / "Spiti.app"
        exported_all = self.tmp_path / "all-products"
        subprocess.run(
            [
                str(XCODE_VERIFY),
                "--export-product",
                f"Release-maccatalyst/Spiti.app={exported_app}",
                "--export-product",
                f".={exported_all}",
                "build",
                "-scheme",
                "Spiti",
            ],
            env=self.base_env(FAKE_CREATE_PRODUCT="1"),
            check=True,
        )
        self.assertEqual(
            (exported_app / "Contents" / "MacOS" / "Spiti").read_text(),
            "binary-payload",
        )
        self.assertEqual(
            (exported_all / "SpitiUIReview.xctestrun").read_text(),
            "xctestrun-payload",
        )

    def test_export_product_rejects_traversal(self) -> None:
        res = subprocess.run(
            [
                str(XCODE_VERIFY),
                "--export-product",
                f"../escape={self.tmp_path / 'out'}",
                "build",
            ],
            env=self.base_env(),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("Invalid --export-product", res.stderr)

    def test_sigint_releases_lock_for_next_run(self) -> None:
        p1 = subprocess.Popen(
            [str(XCODE_VERIFY), "test"],
            env=self.base_env(FAKE_MODE="sleep", FAKE_SLEEP="5.0"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            time.sleep(0.15)
            p1.send_signal(signal.SIGINT)
            p1.wait(timeout=5)
            self.assertEqual(p1.returncode, 128 + signal.SIGINT)
        finally:
            if p1.stdout:
                p1.stdout.close()
            if p1.stderr:
                p1.stderr.close()

        rec = self.tmp_path / "after-sigint.json"
        res = subprocess.run(
            [str(XCODE_VERIFY), "build"],
            env=self.base_env(FAKE_RECORD=str(rec)),
            timeout=5,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        self.assertTrue(rec.exists())

    def test_m3_rejects_cold_slice_below_60_gib(self) -> None:
        rec = self.tmp_path / "cold-rejected.json"
        res = subprocess.run(
            [
                str(XCODE_VERIFY),
                "test",
                "-scheme",
                "Spiti",
                "-destination",
                "platform=iOS Simulator,id=TEST-UDID",
            ],
            env=self.m3_env(45.0, FAKE_RECORD=str(rec)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("refusing cold Xcode build on M3", res.stderr)
        self.assertIn("Debug-iphonesimulator", res.stderr)
        self.assertFalse(rec.exists())

    def test_m3_allows_warm_catalyst_and_simulator_below_60_gib(self) -> None:
        self.seed_warm_slice("Debug-maccatalyst")
        self.seed_warm_slice("Release-maccatalyst")
        self.seed_warm_slice("Debug-iphonesimulator")

        cases = [
            (
                "cat-debug",
                ["test", "-scheme", "Spiti", "-destination", "platform=macOS,variant=Mac Catalyst,arch=arm64"],
            ),
            (
                "cat-release",
                [
                    "build",
                    "-scheme",
                    "Spiti",
                    "-configuration",
                    "Release",
                    "-destination",
                    "platform=macOS,arch=arm64,variant=Mac Catalyst",
                ],
            ),
            (
                "sim-debug",
                ["test", "-scheme", "Spiti", "-destination", "platform=iOS Simulator,id=TEST-UDID"],
            ),
        ]
        for label, args in cases:
            rec = self.tmp_path / f"{label}.json"
            res = subprocess.run(
                [str(XCODE_VERIFY), *args],
                env=self.m3_env(42.0, FAKE_RECORD=str(rec)),
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"{label}: {res.stderr}")
            self.assertTrue(rec.exists(), label)

    def test_m3_rejected_clean_reset_preserves_existing_slot(self) -> None:
        slot = self.seed_warm_slice("Debug-maccatalyst")
        keep = slot / "Build" / "Products" / "Debug-maccatalyst" / "Spiti.app" / "marker.txt"
        rec = self.tmp_path / "clean-rejected.json"
        res = subprocess.run(
            [
                str(XCODE_VERIFY),
                "--clean",
                "test",
                "-scheme",
                "Spiti",
                "-destination",
                "platform=macOS,variant=Mac Catalyst,arch=arm64",
            ],
            env=self.m3_env(45.0, FAKE_RECORD=str(rec)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("--clean reset would discard warm slot", res.stderr)
        self.assertTrue(keep.exists())
        self.assertEqual(keep.read_text(), "warm-Debug-maccatalyst")
        self.assertFalse(rec.exists())

    def test_m3_rejected_oversize_reset_preserves_existing_slot(self) -> None:
        slot = self.seed_warm_slice("Debug-maccatalyst")
        keep = slot / "Build" / "Products" / "Debug-maccatalyst" / "Spiti.app" / "marker.txt"
        # Seed a file > 1 MiB and set max cache to 0.0005 GiB (~512 KiB) so oversize_reset triggers.
        (slot / "payload.bin").write_bytes(b"x" * (2 * 1024 * 1024))
        rec = self.tmp_path / "oversize-rejected.json"
        res = subprocess.run(
            [
                str(XCODE_VERIFY),
                "test",
                "-scheme",
                "Spiti",
                "-destination",
                "platform=macOS,variant=Mac Catalyst,arch=arm64",
            ],
            env=self.m3_env(
                45.0,
                SPITI_XCODE_VERIFY_MAX_CACHE_GB="0.0005",
                FAKE_RECORD=str(rec),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("reset would rebuild cold", res.stderr)
        self.assertTrue(keep.exists())
        self.assertFalse(rec.exists())

    def test_m3_opaque_destination_falls_back_to_cold(self) -> None:
        self.seed_warm_slice("Debug-iphonesimulator")
        rec = self.tmp_path / "opaque.json"
        res = subprocess.run(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti", "-destination", "id=89C35297-31B1"],
            env=self.m3_env(45.0, FAKE_RECORD=str(rec)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("unclassified destination", res.stderr)
        self.assertFalse(rec.exists())

    def test_non_m3_and_inspection_pass_through_below_60_gib(self) -> None:
        rec_m1 = self.tmp_path / "m1.json"
        env_m1 = self.m3_env(10.0, cpu_brand="Apple M1 Pro", FAKE_RECORD=str(rec_m1))
        res_m1 = subprocess.run(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti", "-destination", "platform=iOS Simulator,id=TEST"],
            env=env_m1,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_m1.returncode, 0, res_m1.stderr)
        self.assertTrue(rec_m1.exists())

        rec_list = self.tmp_path / "list.json"
        res_list = subprocess.run(
            [str(XCODE_VERIFY), "-list", "-project", "apps/ios/Spiti.xcodeproj"],
            env=self.m3_env(10.0, FAKE_RECORD=str(rec_list)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_list.returncode, 0, res_list.stderr)
        self.assertTrue(rec_list.exists())


if __name__ == "__main__":
    unittest.main()
