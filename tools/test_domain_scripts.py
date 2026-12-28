#!/usr/bin/env python3
"""Unit tests for the 5 thin Sira-facing domain scripts in tools/."""

from __future__ import annotations

import json
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.run_test_wrapper import load_wrapper


TEST_SCRIPT = REPO_ROOT / "tools" / "test"
BUILD_SCRIPT = REPO_ROOT / "tools" / "build"
VERIFY_SCRIPT = REPO_ROOT / "tools" / "verify"
TESTFLIGHT_SCRIPT = REPO_ROOT / "tools" / "testflight"
RUST_FMT_SCRIPT = REPO_ROOT / "tools" / "rust-fmt"


class DomainScriptsTests(unittest.TestCase):
    def test_all_five_scripts_are_executable(self) -> None:
        for script in (TEST_SCRIPT, BUILD_SCRIPT, VERIFY_SCRIPT, TESTFLIGHT_SCRIPT, RUST_FMT_SCRIPT):
            self.assertTrue(script.is_file(), f"Missing {script}")
            self.assertTrue(os.access(script, os.X_OK), f"Not executable: {script}")

    def test_canonical_invocations_stay_within_five_tokens(self) -> None:
        invocations = [
            ["tools/test"],
            ["tools/test", "SpitiTests/FooTests,SpitiTests/BarTests"],
            ["tools/test", "SpitiTests/FooTests", "--all", "--clean"],
            ["tools/test", "SpitiUIReviewTests/BarTests", "--ios", "--ui-review", "--clean"],
            ["tools/build", "mac"],
            ["tools/build", "mac-release", "--clean"],
            ["tools/build", "iphone", "--udid=ABC", "--export=build/dist/Spiti-ios.app", "--clean"],
            ["tools/build", "all"],
            ["tools/verify", "prose-typing"],
            ["tools/verify", "prose-typing", "--mac", "--release", "--snapshot-db=/tmp/db.sqlite"],
            ["tools/testflight", "all"],
            ["tools/testflight", "upload", "--dir=build/dist/testflight"],
            ["tools/rust-fmt"],
            ["tools/rust-fmt", "//crates/notes-peer/..."],
        ]
        for cmd in invocations:
            self.assertLessEqual(len(cmd), 5, f"Exceeds 5-token budget: {cmd}")

    def test_tools_test_command_generation_and_comma_splitting(self) -> None:
        mod = load_wrapper(TEST_SCRIPT, "_test_script_mod")

        # Default: Mac Catalyst Debug
        suites, platform, ui_review, clean = mod.parse_args([])
        self.assertEqual((suites, platform, ui_review, clean), ([], "mac", False, False))
        cmds = mod.build_xcode_verify_commands(suites, platform, ui_review, clean, host_is_m3=True)
        self.assertEqual(len(cmds), 1)
        self.assertIn("platform=macOS,variant=Mac Catalyst", cmds[0])
        self.assertIn("Spiti", cmds[0])
        self.assertIn("CODE_SIGNING_ALLOWED=NO", cmds[0])

        # Comma-split suites + --all + --clean
        suites, platform, ui_review, clean = mod.parse_args(
            ["SpitiTests/A,SpitiTests/B", "--all", "--clean"]
        )
        self.assertEqual(suites, ["SpitiTests/A", "SpitiTests/B"])
        with mock.patch.object(mod, "resolve_simulator_udid", return_value="SIM-IPHONE-UDID") as resolve:
            cmds = mod.build_xcode_verify_commands(suites, platform, ui_review, clean, host_is_m3=True)
        resolve.assert_called_once_with("iphone", host_is_m3=True)
        self.assertEqual(len(cmds), 2)
        self.assertIn("--clean", cmds[0])
        self.assertNotIn("--clean", cmds[1])
        self.assertIn("-only-testing:SpitiTests/A", cmds[0])
        self.assertIn("-only-testing:SpitiTests/B", cmds[0])
        self.assertIn("platform=iOS Simulator,id=SIM-IPHONE-UDID", cmds[1])
        self.assertIn("-parallel-testing-enabled", cmds[1])

        # --ipad + --ui-review
        suites, platform, ui_review, clean = mod.parse_args(["--ipad", "--ui-review"])
        with mock.patch.object(mod, "resolve_simulator_udid", return_value="SIM-IPAD-UDID") as resolve:
            cmds = mod.build_xcode_verify_commands(suites, platform, ui_review, clean, host_is_m3=False)
        resolve.assert_called_once_with("ipad", host_is_m3=False)
        self.assertIn("SpitiUIReview", cmds[0])
        self.assertIn("platform=iOS Simulator,id=SIM-IPAD-UDID", cmds[0])
        self.assertNotIn("-parallel-testing-enabled", cmds[0])

        # Rejects --sim flag
        with self.assertRaises(ValueError):
            mod.parse_args(["--sim", "UUID"])

    def test_tools_build_modes_deterministic_exports_and_iphone_discovery(self) -> None:
        mod = load_wrapper(BUILD_SCRIPT, "_build_script_mod")

        # mac-release deterministic default export
        mode, udid, export_path, clean = mod.parse_args(["mac-release"])
        cmds = mod.build_commands(mode, udid, export_path, clean, host_is_m3=True)
        self.assertEqual(len(cmds), 1)
        self.assertIn(f"Release-maccatalyst/Spiti.app={REPO_ROOT / 'build/dist/Spiti-mac.app'}", cmds[0])
        self.assertIn("-allowProvisioningUpdates", cmds[0])

        # mac-debug-o
        mode, udid, export_path, clean = mod.parse_args(["mac-debug-o", "--export=/tmp/custom.app"])
        cmds = mod.build_commands(mode, udid, export_path, clean, host_is_m3=False)
        self.assertIn("Debug-maccatalyst/Spiti.app=/tmp/custom.app", cmds[0])
        self.assertIn("SWIFT_OPTIMIZATION_LEVEL=-O", cmds[0])

        # iphone auto-discovers Pablo's iPhone (curly apostrophe)
        devicectl_payload = {
            "result": {
                "devices": [
                    {
                        "deviceProperties": {"name": "Pablo\u2019s iPhone"},
                        "hardwareProperties": {"platform": "iOS", "reality": "physical", "udid": "PABLO-UDID-123"},
                    }
                ]
            }
        }

        def fake_devicectl(cmd, **_kwargs):
            out_path = pathlib.Path(cmd[cmd.index("--json-output") + 1])
            out_path.write_text(json.dumps(devicectl_payload), encoding="utf-8")
            return subprocess.CompletedProcess(cmd, 0)

        with mock.patch.object(mod.subprocess, "run", side_effect=fake_devicectl):
            discovered = mod.discover_iphone_udid()
        self.assertEqual(discovered, "PABLO-UDID-123")

        with mock.patch.object(mod, "discover_iphone_udid", return_value="PABLO-UDID-123"):
            cmds = mod.build_commands("iphone", None, None, False, host_is_m3=True)
        self.assertIn("id=PABLO-UDID-123", cmds[0])
        self.assertIn(f"Debug-iphoneos/Spiti.app={REPO_ROOT / 'build/dist/Spiti-ios.app'}", cmds[0])

        # all = mac-release + ios-sim
        with mock.patch.object(mod, "resolve_simulator_udid", return_value="SIM-UDID"):
            cmds = mod.build_commands("all", None, None, True, host_is_m3=True)
        self.assertEqual(len(cmds), 2)
        self.assertIn("--clean", cmds[0])
        self.assertNotIn("--clean", cmds[1])
        self.assertIn("Release-maccatalyst/Spiti.app=", " ".join(cmds[0]))
        self.assertIn("Debug-iphonesimulator/Spiti.app=", " ".join(cmds[1]))

    def test_tools_verify_defaults_to_both_and_passes_snapshot_db_via_env(self) -> None:
        mod = load_wrapper(VERIFY_SCRIPT, "_verify_script_mod")

        feature, platform, release, snapshot_db = mod.parse_args(["prose-typing"])
        self.assertEqual((feature, platform, release, snapshot_db), ("prose-typing", "both", False, None))
        with mock.patch.object(mod, "resolve_simulator_udid", return_value="SIM-UDID") as resolve:
            cmds = mod.build_drive_commands(feature, platform, release, host_is_m3=True)
        resolve.assert_called_once_with("iphone", host_is_m3=True)
        self.assertEqual(len(cmds), 2)
        self.assertIn("mac", cmds[0])
        self.assertIn("ios", cmds[1])
        self.assertIn("SIM-UDID", cmds[1])

        # Rejects --sim flag
        with self.assertRaises(ValueError):
            mod.parse_args(["prose-typing", "--sim=UUID"])

        # Passes --snapshot-db via env
        seen_envs: list[dict[str, str]] = []

        def fake_run(cmd, *, cwd=None, env=None, check=False):
            seen_envs.append(env or {})
            return subprocess.CompletedProcess(cmd, 0)

        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run):
            rc = mod.main(
                ["prose-typing", "--mac", "--release", "--snapshot-db=/tmp/snap.sqlite"],
                host_is_m3=False,
            )
        self.assertEqual(rc, 0)
        self.assertEqual(len(seen_envs), 1)
        self.assertEqual(seen_envs[0].get("SPITI_LAUNCHER_BENCH_SNAPSHOT_DB"), "/tmp/snap.sqlite")

    def test_tools_testflight_archive_upload_and_path_isolation(self) -> None:
        mod = load_wrapper(TESTFLIGHT_SCRIPT, "_testflight_script_mod")

        with tempfile.TemporaryDirectory() as tmp:
            stage = pathlib.Path(tmp) / "tf"
            calls: list[tuple[list[str], dict[str, str] | None]] = []

            def fake_run(cmd, *, cwd=None, env=None, check=False):
                calls.append((cmd, env))
                return subprocess.CompletedProcess(cmd, 0)

            with mock.patch.object(mod.subprocess, "run", side_effect=fake_run):
                rc = mod.main(["all", f"--dir={stage}"], host_is_m3=False)

            self.assertEqual(rc, 0)
            self.assertEqual(len(calls), 2)
            self.assertIn("archive", calls[0][0])
            self.assertIn("-exportArchive", calls[1][0])
            export_env = calls[1][1]
            assert export_env is not None
            self.assertEqual(
                export_env["PATH"],
                f"{pathlib.Path.home() / '.local/bin'}:/usr/bin:/bin:/usr/sbin:/sbin",
            )
            plist_data = plistlib.loads((stage / "ExportOptions.plist").read_bytes())
            self.assertEqual(plist_data["method"], "app-store")
            self.assertEqual(plist_data["destination"], "upload")
            self.assertEqual(plist_data["teamID"], "456SHKPP26")

    def test_tools_rust_fmt_invokes_bazelw_fmt_check(self) -> None:
        mod = load_wrapper(RUST_FMT_SCRIPT, "_rust_fmt_script_mod")
        seen: list[list[str]] = []

        def fake_run(cmd, *, cwd=None, check=False):
            seen.append(cmd)
            return subprocess.CompletedProcess(cmd, 0)

        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run):
            self.assertEqual(mod.main([], host_is_m3=False), 0)
        self.assertEqual(seen[0][-3:], ["build", "--config=fmt-check", "//..."])

    def test_all_five_scripts_require_sira_slot_on_m3(self) -> None:
        cases = [
            (TEST_SCRIPT, []),
            (BUILD_SCRIPT, ["mac"]),
            (VERIFY_SCRIPT, ["prose-typing"]),
            (TESTFLIGHT_SCRIPT, ["archive"]),
            (RUST_FMT_SCRIPT, []),
        ]
        for script, argv in cases:
            with self.subTest(script=script.name):
                mod = load_wrapper(script, f"_m3_guard_{script.name.replace('-', '_')}")
                with mock.patch.object(mod, "require_sira_slot", return_value=2) as guard:
                    rc = mod.main(argv, host_is_m3=True)
                self.assertEqual(rc, 2)
                guard.assert_called_once()


if __name__ == "__main__":
    unittest.main()
