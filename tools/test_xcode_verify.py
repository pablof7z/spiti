#!/usr/bin/env python3
"""Unit tests for tools/xcode-verify queue, warm slot, export, and log pruning."""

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
from unittest import mock

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.run_test_wrapper import load_wrapper


PRODUCTION_XCODE_VERIFY = REPO_ROOT / "tools" / "xcode-verify"
RUN_TEST_WRAPPER = REPO_ROOT / "tools" / "run_test_wrapper.py"
XCODE_VERIFY = PRODUCTION_XCODE_VERIFY


def make_test_wrapper(directory: pathlib.Path) -> pathlib.Path:
    wrapper = directory / "xcode-verify"
    wrapper.write_text(
        f"""#!/usr/bin/env python3
import os, sys
os.execv(sys.executable, [sys.executable, {str(RUN_TEST_WRAPPER)!r}, {str(PRODUCTION_XCODE_VERIFY)!r}, *sys.argv[1:]])
""",
        encoding="utf-8",
    )
    wrapper.chmod(0o755)
    return wrapper


def make_fake_xcodebuild(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "fake-xcodebuild.py"
    script.write_text(
        """#!/usr/bin/env python3
import fcntl, json, os, pathlib, sys, time

args = sys.argv[1:]
mode = os.environ.get("FAKE_MODE", "record")
record_path = os.environ.get("FAKE_RECORD")
if ready_path := os.environ.get("FAKE_READY"):
    pathlib.Path(ready_path).touch()

dd = None
if "-derivedDataPath" in args:
    dd = pathlib.Path(args[args.index("-derivedDataPath") + 1])

if dd is not None:
    if os.environ.get("FAKE_REQUIRE_LOCAL_LOCK") == "1":
        with (dd.parent / "build.lock").open("rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                raise AssertionError("Xcode started without the local output lock")
    if os.environ.get("FAKE_CREATE_LOGS") == "1":
        log_dir = dd / "Logs" / "Test" / "fake.xcresult"
        log_dir.mkdir(parents=True, exist_ok=True)
        (log_dir / "data.bin").write_text("unretained-log")
    if os.environ.get("FAKE_CREATE_PRODUCT") == "1":
        app = dd / "Build" / "Products" / "Release-maccatalyst" / "Spiti.app" / "Contents" / "MacOS"
        app.mkdir(parents=True, exist_ok=True)
        (app / "Spiti").write_text("binary-payload")
        (dd / "Build" / "Products" / "SpitiUIReview.xctestrun").write_text("xctestrun-payload")

results = os.environ.get("FAKE_TEST_RESULTS")
if results is not None and "-resultBundlePath" in args:
    bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
    bundle.mkdir(parents=True, exist_ok=True)
    (bundle / "tests.json").write_text(results)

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


def make_fake_build_slot(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "build-slot"
    script.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys

args = sys.argv[1:]
assert args[:4] == ["run", "--label", "Household Xcode", "--"], args
cache = pathlib.Path(os.environ["SPITI_XCODE_VERIFY_CACHE_DIR"])
before = cache.exists()
rc = int(os.environ.get("FAKE_SLOT_REJECT", "0"))
if rc == 0:
    rc = subprocess.run(args[4:]).returncode
if record := os.environ.get("FAKE_SLOT_RECORD"):
    export = os.environ.get("FAKE_SLOT_EXPORT")
    pathlib.Path(record).write_text(json.dumps({
        "cache_before_admission": before,
        "logs_at_release": (cache / "slot-0" / "Logs").exists(),
        "export_at_release": pathlib.Path(export).is_file() if export else False,
    }))
sys.exit(rc)
""",
        encoding="utf-8",
    )
    script.chmod(0o755)
    return script


class XcodeVerifyTests(unittest.TestCase):
    def setUp(self) -> None:
        global XCODE_VERIFY
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = pathlib.Path(self.tmp.name)
        XCODE_VERIFY = make_test_wrapper(self.tmp_path)
        self.cache_dir = self.tmp_path / "cache"
        self.fake_bin = make_fake_xcodebuild(self.tmp_path)
        self.fake_slot = make_fake_build_slot(self.tmp_path)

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
        env["SPITI_TEST_HOST_IS_M3"] = "0"
        env["SPITI_XCODE_VERIFY_TEST_BUILD_SLOT"] = str(self.fake_slot)
        env.pop("SPITI_XCODE_VERIFY_TEST_FREE_BYTES", None)
        env.update(extra)
        return env

    def test_cpu_brand_environment_cannot_bypass_m3_detection(self) -> None:
        module = load_wrapper(PRODUCTION_XCODE_VERIFY, "_xcode_cpu_bypass_test")
        with (
            mock.patch.dict(
                os.environ,
                {"SPITI_XCODE_VERIFY_TEST_CPU_BRAND": "Apple M1 Pro"},
                clear=False,
            ),
            mock.patch.object(module, "is_m3_host", return_value=True) as detect,
            mock.patch.object(module, "enter_build_slot", return_value=73) as enter,
        ):
            returncode = module.main(["build"])

        self.assertEqual(returncode, 73)
        detect.assert_called_once_with(None)
        enter.assert_called_once()
        self.assertNotIn(
            "SPITI_XCODE_VERIFY_TEST_CPU_BRAND", PRODUCTION_XCODE_VERIFY.read_text()
        )

    def m3_env(self, free_gb: float, host_is_m3: bool = True, **extra: str) -> dict[str, str]:
        env = self.base_env(
            SPITI_TEST_HOST_IS_M3="1" if host_is_m3 else "0",
            SPITI_XCODE_VERIFY_ADMISSION_FORCE="1" if host_is_m3 else "0",
            SPITI_XCODE_VERIFY_TEST_FREE_BYTES=str(int(free_gb * 1024 * 1024 * 1024)),
            **extra,
        )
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

    def test_global_admission_precedes_local_lock_and_outlasts_export_and_cleanup(self) -> None:
        record = self.tmp_path / "slot.json"
        exported = self.tmp_path / "exported"
        result = subprocess.run(
            [str(XCODE_VERIFY), "--export-product", f".={exported}", "build", "-scheme", "Spiti"],
            env=self.m3_env(
                80.0,
                FAKE_SLOT_RECORD=str(record),
                FAKE_SLOT_EXPORT=str(exported / "SpitiUIReview.xctestrun"),
                FAKE_CREATE_PRODUCT="1",
                FAKE_CREATE_LOGS="1",
                FAKE_REQUIRE_LOCAL_LOCK="1",
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(record.read_text()), {
            "cache_before_admission": False,
            "logs_at_release": False,
            "export_at_release": True,
        })

    def test_global_rejection_prevents_disk_admission_and_xcode(self) -> None:
        record = self.tmp_path / "slot.json"
        launched = self.tmp_path / "xcode.json"
        result = subprocess.run(
            [str(XCODE_VERIFY), "build"],
            env=self.m3_env(
                1.0, FAKE_SLOT_REJECT="75", FAKE_SLOT_RECORD=str(record), FAKE_RECORD=str(launched)
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertFalse(json.loads(record.read_text())["cache_before_admission"])
        self.assertFalse(self.cache_dir.exists())
        self.assertFalse(launched.exists())

    def test_m3_requires_coordinator_for_heavy_commands_only(self) -> None:
        self.fake_slot.unlink()
        launched = self.tmp_path / "xcode.json"
        env = self.m3_env(80.0, FAKE_RECORD=str(launched), SPITI_XCODE_VERIFY_SKIP_DISK_CHECK="1")
        result = subprocess.run(
            [str(XCODE_VERIFY), "test"], env=env, capture_output=True, text=True, timeout=10
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("could not start build-slot", result.stderr)
        self.assertFalse(launched.exists())
        self.assertFalse(self.cache_dir.exists())

        subprocess.run([str(XCODE_VERIFY), "-version"], env=env, check=True, timeout=10)
        self.assertTrue(launched.exists())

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

    def test_targeted_run_requires_a_pass_for_every_selector(self) -> None:
        xcrun = self.tmp_path / "xcrun"
        xcrun.write_text(
            "#!/usr/bin/env python3\n"
            "import pathlib, sys\n"
            "args = sys.argv[1:]\n"
            "assert args[:4] == ['xcresulttool', 'get', 'test-results', 'tests']\n"
            "print((pathlib.Path(args[args.index('--path') + 1]) / 'tests.json').read_text())\n",
            encoding="utf-8",
        )
        xcrun.chmod(xcrun.stat().st_mode | stat.S_IXUSR)

        def run(
            nodes: list[dict], *selection: str, action: str = "test", build_args: tuple[str, ...] = ()
        ) -> subprocess.CompletedProcess[str]:
            return subprocess.run(
                [str(XCODE_VERIFY), action, "-scheme", "Spiti",
                 *(f"-only-testing:{value}" for value in selection), *build_args],
                env=self.base_env(
                    FAKE_TEST_RESULTS=json.dumps({"testNodes": nodes}),
                    PATH=str(self.tmp_path) + os.pathsep + os.environ["PATH"],
                ),
                capture_output=True,
                text=True,
            )

        # A stale suite was still selected after the Views rename. Xcode could
        # report zero tests, or report only the other suites as passed.
        stale = "SpitiTests/SavedViewsTests"
        result = run([], stale)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(f"no passing test matched -only-testing:{stale}", result.stderr)

        valid = "SpitiTests/WorkspaceSidebarTreeTests/testSidebarTreeGuideGeometryMergesConsecutiveChildrenIntoContinuousBars"
        nodes = [{
            "name": "SpitiTests",
            "nodeType": "Unit test bundle",
            "children": [
                {"nodeType": "Test Case", "result": "Passed",
                 "nodeIdentifier": valid.removeprefix("SpitiTests/") + "()"},
                {"nodeType": "Test Case", "result": "Skipped",
                 "nodeIdentifier": "WorkspaceSidebarTreeTests/testFixtureForAnotherPlatform()"},
            ],
        }]
        result = run(nodes, valid, stale)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(stale, result.stderr)
        self.assertNotIn(valid, result.stderr)

        skipped = "SpitiTests/WorkspaceSidebarTreeTests/testFixtureForAnotherPlatform"
        result = run(nodes, skipped, action="test-without-building")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(skipped, result.stderr)

        bundle = self.tmp_path / "retained.xcresult"
        result = run(
            nodes, valid, "SpitiTests/WorkspaceSidebarTreeTests", "SpitiTests",
            build_args=("-resultBundlePath", str(bundle)),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((bundle / "tests.json").is_file())
        self.assertFalse((self.cache_dir / "slot-0" / "Logs").exists())

        result = run([], stale, action="build-for-testing")
        self.assertEqual(result.returncode, 0, result.stderr)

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
        ready = self.tmp_path / "xcode-running"
        p1 = subprocess.Popen(
            [str(XCODE_VERIFY), "test", "-scheme", "Spiti"],
            env=self.base_env(
                FAKE_MODE="sleep", FAKE_SLEEP="0.5", FAKE_RECORD=str(rec1), FAKE_READY=str(ready)
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        for _ in range(500):
            if ready.exists() or p1.poll() is not None:
                break
            time.sleep(0.01)
        self.assertTrue(ready.exists(), "first Xcode fixture did not start")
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
        ready = self.tmp_path / "xcode-running"
        p1 = subprocess.Popen(
            [str(XCODE_VERIFY), "test"],
            env=self.base_env(FAKE_MODE="sleep", FAKE_SLEEP="5.0", FAKE_READY=str(ready)),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            for _ in range(500):
                if ready.exists() or p1.poll() is not None:
                    break
                time.sleep(0.01)
            self.assertTrue(ready.exists(), "Xcode fixture did not start before SIGINT")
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

    def test_m3_allows_warm_catalyst_and_simulator_at_40_gib(self) -> None:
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
                env=self.m3_env(40.0, FAKE_RECORD=str(rec)),
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"{label}: {res.stderr}")
            self.assertTrue(rec.exists(), label)

    def test_m3_rejects_warm_catalyst_before_build_or_export_below_40_gib(self) -> None:
        slot = self.seed_warm_slice("Release-maccatalyst")
        keep = slot / "Build/Products/Release-maccatalyst/Spiti.app/marker.txt"
        log = slot / "Logs/keep.log"
        log.parent.mkdir()
        log.write_text("previous logs")
        export = self.tmp_path / "exported.app"
        record = self.tmp_path / "warm-rejected.json"
        args = [
            str(XCODE_VERIFY), "--export-product", f"Release-maccatalyst/Spiti.app={export}",
            "build", "-scheme", "Spiti", "-configuration", "Release",
            "-destination", "platform=macOS,variant=Mac Catalyst,arch=arm64",
        ]
        for free_gib in (40 - 1 / 1024**3, 39.0, 18.6):
            with self.subTest(free_gib=free_gib):
                result = subprocess.run(
                    args,
                    env=self.m3_env(free_gib, FAKE_RECORD=str(record)),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("refusing warm Xcode build on M3", result.stderr)
                self.assertIn("below the 40 GiB reserve", result.stderr)
                self.assertIn(f"{int(free_gib * 1024**3):,} bytes", result.stderr)
                self.assertIn("Free disk space", result.stderr)
                self.assertIn("SPITI_XCODE_VERIFY_SKIP_DISK_CHECK=1", result.stderr)
                self.assertFalse(record.exists())
                self.assertFalse(export.exists())
                self.assertEqual(log.read_text(), "previous logs")
                self.assertEqual(keep.read_text(), "warm-Release-maccatalyst")

    def test_m3_explicit_disk_override_still_allows_warm_catalyst_below_40_gib(self) -> None:
        self.seed_warm_slice("Debug-maccatalyst")
        record = self.tmp_path / "override.json"
        slot_record = self.tmp_path / "slot-record.json"
        result = subprocess.run(
            [str(XCODE_VERIFY), "build", "-destination", "platform=macOS,variant=Mac Catalyst,arch=arm64"],
            env=self.m3_env(
                18.6,
                SPITI_XCODE_VERIFY_SKIP_DISK_CHECK="1",
                FAKE_RECORD=str(record),
                FAKE_SLOT_RECORD=str(slot_record),
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(record.exists())
        self.assertTrue(slot_record.exists())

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
        self.assertNotIn("Reuse a warm slice", res.stderr)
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
        env_m1 = self.m3_env(10.0, host_is_m3=False, FAKE_RECORD=str(rec_m1))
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

    def test_inspection_neither_opens_cache_nor_enters_coordinator(self) -> None:
        self.fake_slot.unlink()
        cache = self.tmp_path / "cache-is-a-file"
        cache.write_text("untouched")
        record = self.tmp_path / "invocation.json"
        env = self.m3_env(
            0.0, FAKE_RECORD=str(record), SPITI_XCODE_VERIFY_CACHE_DIR=str(cache),
            SPITI_XCODE_VERIFY_CLEAN="1",
        )
        for args in (
            ["-version"], ["-showsdks", "-json"], ["-usage"],
            ["-list", "-project", "Spiti.xcodeproj", "-json"],
            ["-showdestinations", "-scheme", "Spiti"],
            ["-showBuildSettings", "-scheme", "Spiti", "CODE_SIGNING_ALLOWED=NO"],
        ):
            with self.subTest(args=args):
                result = subprocess.run(
                    [str(XCODE_VERIFY), *args], env=env, capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(record.read_text())["args"], args)
        self.assertEqual(cache.read_text(), "untouched")

    def test_inspection_flag_cannot_bypass_admission_for_mixed_invocation(self) -> None:
        record = self.tmp_path / "invocation.json"
        for args in (["build", "-list"], ["-list", "-resolvePackageDependencies"]):
            with self.subTest(args=args):
                result = subprocess.run(
                    [str(XCODE_VERIFY), *args],
                    env=self.m3_env(0.0, FAKE_SLOT_REJECT="75", FAKE_RECORD=str(record)),
                    capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(result.returncode, 75, result.stderr)
                self.assertFalse(record.exists())
                self.assertFalse(self.cache_dir.exists())

    def seed_worktree_project(self, name: str, ffi_header_body: str) -> tuple[pathlib.Path, pathlib.Path]:
        wt = self.tmp_path / name
        proj = wt / "apps" / "ios" / "Spiti.xcodeproj"
        proj.mkdir(parents=True, exist_ok=True)
        hdr = (
            wt
            / "build"
            / "notes-peer"
            / "NotesPeer"
            / "NotesPeerFFI.xcframework"
            / "ios-arm64-maccatalyst"
            / "Headers"
            / "spiti_hostFFI.h"
        )
        hdr.parent.mkdir(parents=True, exist_ok=True)
        hdr.write_text(ffi_header_body, encoding="utf-8")
        return proj, hdr

    def seed_module_caches(self, slot: pathlib.Path) -> dict[str, pathlib.Path]:
        swift_pcm = (
            slot
            / "Build"
            / "Intermediates.noindex"
            / "SwiftExplicitPrecompiledModules"
            / "spiti_hostFFI-AAA.pcm"
        )
        clang_pcm = (
            slot
            / "Build"
            / "Intermediates.noindex"
            / "ExplicitPrecompiledModules"
            / "cmark_gfm-BBB.pcm"
        )
        session_val = slot / "ModuleCache.noindex" / "Session.modulevalidation"
        keep_modcache = slot / "ModuleCache.noindex" / "keep.pcm"
        sdk_pcm = slot / "SDKExplicitPrecompiledModules" / "Foundation-SDK.pcm"
        for p, body in [
            (swift_pcm, "swift-pcm"),
            (clang_pcm, "clang-pcm"),
            (session_val, "session"),
            (keep_modcache, "keep-modcache"),
            (sdk_pcm, "sdk-pcm"),
        ]:
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(body, encoding="utf-8")
        return {
            "swift_pcm": swift_pcm,
            "clang_pcm": clang_pcm,
            "session_val": session_val,
            "keep_modcache": keep_modcache,
            "sdk_pcm": sdk_pcm,
        }

    def test_module_cache_invalidation_uses_header_content_not_mtime_and_preserves_products(self) -> None:
        slot = self.seed_warm_slice("Debug-maccatalyst")
        proj_a, hdr_a = self.seed_worktree_project("wt-a", "typedef int v1_header;\n")

        # First run records context; seed caches after first run so repeat run is a true no-op.
        subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            check=True,
        )
        caches = self.seed_module_caches(slot)

        # Same project + same header content (even if mtime changes) => no invalidation.
        os.utime(hdr_a, (1700000100, 1700000100))
        res_same = subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertNotIn("invalidated SwiftExplicitPrecompiledModules", res_same.stderr)
        self.assertTrue(caches["swift_pcm"].exists())
        self.assertTrue(caches["clang_pcm"].exists())
        self.assertTrue(caches["session_val"].exists())

        # Change header content AND backdate mtime older than before => must invalidate ONLY
        # SwiftExplicitPrecompiledModules and Session.modulevalidation, preserving ExplicitPrecompiledModules.
        hdr_a.write_text("typedef int v2_older_mtime;\n", encoding="utf-8")
        os.utime(hdr_a, (1600000000, 1600000000))
        res_changed = subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn("invalidated SwiftExplicitPrecompiledModules", res_changed.stderr)
        self.assertFalse(caches["swift_pcm"].exists())
        self.assertFalse(caches["session_val"].exists())
        # ExplicitPrecompiledModules (tracked by XCBuildData/build.db), Products, intermediates,
        # SDK explicit modules, and rest of ModuleCache.noindex preserved.
        self.assertTrue(caches["clang_pcm"].exists())
        self.assertTrue((slot / "Build" / "Products" / "Debug-maccatalyst" / "Spiti.app" / "marker.txt").exists())
        self.assertTrue(
            (slot / "Build" / "Intermediates.noindex" / "Spiti.build" / "Debug-maccatalyst" / "Spiti.build" / "state.bin").exists()
        )
        self.assertTrue(caches["sdk_pcm"].exists())
        self.assertTrue(caches["keep_modcache"].exists())

    def test_module_cache_invalidation_triggers_on_project_switch_only(self) -> None:
        slot = self.seed_warm_slice("Debug-iphonesimulator")
        proj_a, _ = self.seed_worktree_project("wt-switch-a", "same-header\n")
        proj_b, _ = self.seed_worktree_project("wt-switch-b", "same-header\n")

        subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            check=True,
        )
        caches = self.seed_module_caches(slot)

        res = subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_b)],
            env=self.base_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn("invalidated SwiftExplicitPrecompiledModules", res.stderr)
        self.assertFalse(caches["swift_pcm"].exists())
        self.assertFalse(caches["session_val"].exists())
        self.assertTrue(caches["clang_pcm"].exists())
        self.assertTrue(caches["sdk_pcm"].exists())
        self.assertTrue(caches["keep_modcache"].exists())
        self.assertTrue((slot / "Build" / "Products" / "Debug-iphonesimulator" / "Spiti.app" / "marker.txt").exists())

    def test_self_heals_stale_build_db_when_explicit_precompiled_scans_missing(self) -> None:
        slot = self.seed_warm_slice("Debug-maccatalyst")
        proj_a, _ = self.seed_worktree_project("wt-heal", "hdr\n")
        build_db = slot / "Build" / "Intermediates.noindex" / "XCBuildData" / "build.db"
        build_db.parent.mkdir(parents=True, exist_ok=True)
        build_db.write_text("stale-db", encoding="utf-8")
        # Empty ExplicitPrecompiledModules (only modules.timestamp, no .scan/.pcm).
        exp_dir = slot / "Build" / "Intermediates.noindex" / "ExplicitPrecompiledModules"
        exp_dir.mkdir(parents=True, exist_ok=True)
        (exp_dir / "modules.timestamp").write_text("", encoding="utf-8")

        res = subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn("removed stale XCBuildData/build.db", res.stderr)
        self.assertFalse(build_db.exists())
        self.assertTrue((slot / "Build" / "Products" / "Debug-maccatalyst" / "Spiti.app" / "marker.txt").exists())

    def test_rejected_admission_does_not_invalidate_module_caches(self) -> None:
        slot = self.seed_warm_slice("Debug-maccatalyst")
        proj_a, _ = self.seed_worktree_project("wt-rej-a", "hdr-a\n")
        proj_b, _ = self.seed_worktree_project("wt-rej-b", "hdr-b\n")

        subprocess.run(
            [str(XCODE_VERIFY), "build", "-project", str(proj_a)],
            env=self.base_env(),
            check=True,
        )
        caches = self.seed_module_caches(slot)

        # Request a cold simulator slice from proj_b below 60 GiB on M3 => rejected before invalidation.
        res = subprocess.run(
            [
                str(XCODE_VERIFY),
                "test",
                "-project",
                str(proj_b),
                "-destination",
                "platform=iOS Simulator,id=TEST",
            ],
            env=self.m3_env(45.0),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertTrue(caches["swift_pcm"].exists())
        self.assertTrue(caches["clang_pcm"].exists())
        self.assertTrue(caches["session_val"].exists())


if __name__ == "__main__":
    unittest.main()
