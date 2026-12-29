"""Unit and contract tests for the unified Spiti+ Mac GUI verification harness."""

from __future__ import annotations

import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

HARNESS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(HARNESS_DIR))

import bench_runner
import mac_harness_core
import workflow_runner


class MacHarnessTests(unittest.TestCase):
    def test_run_driver_fails_closed_when_status_file_missing(self) -> None:
        with tempfile.TemporaryDirectory(prefix="spiti-test-crash-") as td:
            app = Path(td) / "CrashDriver.app"
            exe = app / "Contents" / "MacOS" / "CrashDriver"
            exe.parent.mkdir(parents=True)
            with (app / "Contents" / "Info.plist").open("wb") as f:
                plistlib.dump({
                    "CFBundleName": "CrashDriver",
                    "CFBundleIdentifier": "app.pfer.spiti.test-crash-driver",
                    "CFBundleExecutable": "CrashDriver",
                    "CFBundlePackageType": "APPL",
                    "CFBundleVersion": "1",
                    "LSBackgroundOnly": True,
                }, f)
            exe.write_text("#!/bin/sh\necho 'boom' >&2\nexit 1\n", encoding="utf-8")
            exe.chmod(0o755)

            raw = mac_harness_core.run_driver_raw(app, ["--preflight"])
            self.assertNotEqual(raw.returncode, 0)
            code, payload = mac_harness_core.run_driver(app, ["--preflight"])
            self.assertNotEqual(code, 0)
            self.assertNotIsInstance(payload, dict) if payload else self.assertEqual(payload, {})

    def test_run_driver_parses_trailing_json_line_with_noisy_stdout(self) -> None:
        with tempfile.TemporaryDirectory(prefix="spiti-test-noisy-") as td:
            script = Path(td) / "noisy-driver"
            script.write_text(
                "#!/bin/sh\n"
                "echo 'objc[999]: Class Foo is implemented in both A and B.'\n"
                "echo '{\"ready\": true, \"hid_idle_s\": 10.0}'\n",
                encoding="utf-8",
            )
            script.chmod(0o755)
            code, payload = mac_harness_core.run_driver(script, ["--preflight"])
            self.assertEqual(code, 0)
            self.assertIsInstance(payload, dict)
            self.assertTrue(payload["ready"])

    def test_wait_for_hud_countdown_fails_closed_on_hid_idle_error(self) -> None:
        sent_phases: list[str] = []

        class FakeHUD:
            action = None
            paused = False

            def start(self) -> None:
                pass

            def send(self, payload: dict) -> None:
                sent_phases.append(payload["phase"])
                if len(sent_phases) >= 2:
                    self.action = {"action": "cancel"}

            def close(self) -> None:
                pass

        failed_idle = subprocess.CompletedProcess(["--hid-idle"], 1, "", "err")
        with mock.patch.object(mac_harness_core, "run_driver_raw", return_value=failed_idle), \
             mock.patch.object(mac_harness_core.time, "sleep", return_value=None):
            with self.assertRaises(mac_harness_core.HUDDismissed) as ctx:
                mac_harness_core.wait_for_hud_countdown(Path("/nonexistent"), FakeHUD(), "Test", 3, 5)
            self.assertEqual(ctx.exception.exit_code, 76)
            self.assertTrue(all(p == "idle_wait" for p in sent_phases))

    def test_compare_reports_rejects_non_benchmark_report(self) -> None:
        with tempfile.TemporaryDirectory(prefix="spiti-test-cmp-") as td:
            a = Path(td) / "pinned.json"
            b = Path(td) / "typing.json"
            a.write_text(json.dumps({"scenario": "pinned-sidebar", "overall_passed": True}), encoding="utf-8")
            b.write_text(json.dumps({"config": {"mode": "editor"}, "integrity_ok": True}), encoding="utf-8")
            err = io.StringIO()
            with redirect_stderr(err), self.assertRaises(SystemExit) as ctx:
                bench_runner.compare_reports(a, b)
            self.assertEqual(ctx.exception.code, 2)
            self.assertIn("must be typing/omnibar benchmark reports", err.getvalue())

    def test_compare_reports_warns_on_integrity_false(self) -> None:
        with tempfile.TemporaryDirectory(prefix="spiti-test-cmp-warn-") as td:
            a = Path(td) / "a.json"
            b = Path(td) / "b.json"
            a.write_text(json.dumps({"config": {"mode": "editor"}, "integrity_ok": True, "app_metrics": {"inp_p50_ms": 8.0}}), encoding="utf-8")
            b.write_text(json.dumps({"config": {"mode": "editor"}, "integrity_ok": False, "app_metrics": {"inp_p50_ms": 0.0}}), encoding="utf-8")
            out, err = io.StringIO(), io.StringIO()
            with redirect_stdout(out), redirect_stderr(err):
                bench_runner.compare_reports(a, b)
            self.assertIn("integrity_ok=False", err.getvalue())

    def test_create_isolated_snapshot_cleans_up_on_backup_error(self) -> None:
        with tempfile.TemporaryDirectory(prefix="spiti-test-snap-") as td:
            src = Path(td) / "source"
            src.mkdir()
            (src / "workspace.sqlite").write_text("not a sqlite db", encoding="utf-8")
            before = set(Path("/tmp").glob("spiti-omnibar-snapshot.*"))
            with self.assertRaises(RuntimeError):
                bench_runner.create_isolated_snapshot(src)
            after = set(Path("/tmp").glob("spiti-omnibar-snapshot.*"))
            self.assertEqual(after - before, set())

    def test_resolve_nstempdir_works_without_swift_cli(self) -> None:
        temp_dir = workflow_runner.resolve_nstempdir()
        self.assertTrue(temp_dir.is_dir())

    def test_installed_driver_rejects_non_spiti_and_preserves_text_arg(self) -> None:
        if not mac_harness_core.DRIVER_APP.is_dir():
            self.skipTest("Spiti UI Driver.app not installed")
        non_spiti_pid = str(os.getpid())
        for argv in (
            ["--select-all-delete", "--pid", non_spiti_pid],
            ["--focus-editor", "--pid", non_spiti_pid],
            ["--type-stream", "--pid", non_spiti_pid, "--text", "--hid-idle"],
        ):
            res = mac_harness_core.run_driver_raw(mac_harness_core.DRIVER_APP, argv)
            self.assertEqual(res.returncode, 3, f"expected exit 3 for {argv}, got {res.returncode} ({res.stdout!r} {res.stderr!r})")


if __name__ == "__main__":
    unittest.main()
