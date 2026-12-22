#!/usr/bin/env python3
"""Exercise tools/bazelw admission without launching a real build."""

from __future__ import annotations

import getpass
import hashlib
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

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.run_test_wrapper import load_wrapper


BAZELW = REPO_ROOT / "tools" / "bazelw"
RUN_TEST_WRAPPER = REPO_ROOT / "tools" / "run_test_wrapper.py"
CANONICAL_HOUSEHOLD = pathlib.Path("/Users/pablofernandez/Work/household")


def make_fake_bazel(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "fake-bazel.py"
    script.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, sys
rec = os.environ.get("FAKE_BAZEL_RECORD")
if rec:
    result = {"argv": sys.argv[1:], "cwd": os.getcwd(), "tmpdir": os.environ["TMPDIR"]}
    if os.environ.get("FAKE_BAZEL_READ_STDIN"):
        result["stdin"] = sys.stdin.read()
    pathlib.Path(rec).write_text(json.dumps(result))
sys.exit(int(os.environ.get("FAKE_BAZEL_EXIT", "0")))
""",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    return script


def make_fake_slot(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "build-slot"
    script.write_text(
        """#!/usr/bin/env python3
import fcntl, os, pathlib, subprocess, sys

action, label_flag, label, separator, *worker = sys.argv[1:]
assert (action, label_flag, separator) == ("run", "--label", "--")
assert label in ("Household Xcode", "Household Bazel", "Household NotesPeer")
state = pathlib.Path(os.environ["BUILD_SLOT_STATE_DIR"])
state.mkdir(exist_ok=True)
with (state / "lock").open("a+") as lock:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("build-slot: waiting for holder", file=sys.stderr, flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
    sys.exit(subprocess.run(worker).returncode)
""",
        encoding="utf-8",
    )
    script.chmod(0o755)
    return script


def make_fake_workspace(base: pathlib.Path, name: str) -> pathlib.Path:
    ws = base / name
    tools_dir = ws / "tools"
    tools_dir.mkdir(parents=True)
    real = tools_dir / "bazelw-real"
    shutil.copy2(BAZELW, real)
    shutil.copy2(BAZELW.with_name("build_slot.py"), tools_dir)
    dst = tools_dir / "bazelw"
    dst.write_text(
        f"""#!/usr/bin/env python3
import os, sys
os.execv(sys.executable, [sys.executable, {str(RUN_TEST_WRAPPER)!r}, {str(real)!r}, *sys.argv[1:]])
""",
        encoding="utf-8",
    )
    dst.chmod(dst.stat().st_mode | stat.S_IXUSR)
    return ws


def populate_warm_output_base(ob: pathlib.Path) -> None:
    ac = ob / "action_cache"
    ac.mkdir(parents=True, exist_ok=True)
    (ac / "action_cache.blaze").write_bytes(b"warm-action-cache")
    bin_dir = ob / "execroot" / "_main" / "bazel-out" / "darwin_arm64-fastbuild" / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    (bin_dir / "spiti").write_bytes(b"binary")


class HostClassificationTests(unittest.TestCase):
    def test_darwin_probe_errors_and_unknown_results_require_admission(self) -> None:
        from tools import build_slot

        with mock.patch.object(build_slot.sys, "platform", "darwin"):
            for error in (OSError("probe unavailable"), subprocess.CalledProcessError(1, "sysctl")):
                with self.subTest(error=error), mock.patch.object(
                    build_slot.subprocess, "check_output", side_effect=error
                ):
                    self.assertTrue(build_slot.is_m3_host(None))
            for brand in ("", "unknown", "Apple M3 Max"):
                with self.subTest(brand=brand), mock.patch.object(
                    build_slot.subprocess, "check_output", return_value=brand
                ):
                    self.assertTrue(build_slot.is_m3_host(None))
            for brand in ("Apple M1 Pro", "Apple M2", "Apple M4 Max", "Intel(R) Core(TM)"):
                with self.subTest(brand=brand), mock.patch.object(
                    build_slot.subprocess, "check_output", return_value=brand
                ):
                    self.assertFalse(build_slot.is_m3_host(None))


class BazelwAdmissionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.fake_bazel = make_fake_bazel(self.root)
        self.ws = make_fake_workspace(self.root, "ws")
        self.custom_our = self.root / "bazel-user-root"
        self.custom_our.mkdir()
        self.fake_slot = make_fake_slot(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["SPITI_BAZEL_BIN"] = str(self.fake_bazel)
        env["SPITI_BAZEL_ADMISSION_FORCE"] = "1"
        env["SPITI_BAZEL_MIN_COLD_FREE_GB"] = "60"
        env.pop("SPITI_BAZEL_SKIP_DISK_CHECK", None)
        env.pop("SPITI_BAZEL_TEST_FREE_BYTES", None)
        env["SPITI_TEST_HOST_IS_M3"] = "0"
        env["SPITI_BAZEL_TEST_BUILD_SLOT"] = str(self.fake_slot)
        env["BUILD_SLOT_STATE_DIR"] = str(self.root / "global-slot")
        env["CC"] = "/usr/bin/cc"
        env["SDKROOT"] = str(self.root / "fake-sdk")
        env.update(extra)
        return env

    def test_cpu_brand_environment_cannot_bypass_m3_detection(self) -> None:
        module = load_wrapper(BAZELW, "_bazelw_cpu_bypass_test")
        with (
            mock.patch.dict(
                os.environ, {"SPITI_BAZEL_TEST_CPU_BRAND": "Apple M1 Pro"}, clear=False
            ),
            mock.patch.object(module, "is_m3_host", return_value=True) as detect,
            mock.patch.object(module, "enter_build_slot", return_value=73) as enter,
        ):
            returncode = module.main(["build", "//..."])

        self.assertEqual(returncode, 73)
        detect.assert_called_once_with(None)
        enter.assert_called_once()
        self.assertNotIn("SPITI_BAZEL_TEST_CPU_BRAND", BAZELW.read_text())

    def test_cold_missing_output_base_rejected_below_reserve(self) -> None:
        rec = self.root / "rec.json"
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", "test", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec),
                SPITI_BAZEL_TEST_FREE_BYTES=str(50 * 1024**3),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertIn("refusing cold Bazel `test` on M3", res.stderr)
        self.assertFalse(rec.exists(), "bazel must not be invoked when cold admission fails")

    def test_initialized_empty_or_failed_execroot_still_classified_cold(self) -> None:
        ws_real = os.path.realpath(str(self.ws))
        ob = self.custom_our / hashlib.md5(ws_real.encode()).hexdigest()
        # Simulate an initialized/cleaned/failed first run: execroot exists, but no
        # action_cache.blaze or populated bazel-out/*/bin.
        (ob / "execroot" / "_main" / "bazel-out").mkdir(parents=True)
        (ob / "action_cache").mkdir(parents=True)
        (ob / "action_cache" / "action_cache.blaze").write_bytes(b"")

        rec = self.root / "rec.json"
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", "build", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec),
                SPITI_BAZEL_TEST_FREE_BYTES=str(40 * 1024**3),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)
        self.assertFalse(rec.exists())

    def test_genuinely_warm_output_base_passes_at_warm_floor(self) -> None:
        ws_real = os.path.realpath(str(self.ws))
        ob = self.custom_our / hashlib.md5(ws_real.encode()).hexdigest()
        populate_warm_output_base(ob)

        rec = self.root / "rec.json"
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), "--output_user_root", str(self.custom_our), "test", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec),
                SPITI_BAZEL_TEST_FREE_BYTES=str(40 * 1024**3),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(rec.exists())

    def test_warm_output_base_rechecks_free_space_for_every_build(self) -> None:
        output_base = self.root / "warm-output"
        populate_warm_output_base(output_base)
        executable = self.ws / "tools/bazelw"
        cases = (
            (40 * 1024**3, ["test", "//...", "--test_output=errors"], 0),
            (40 * 1024**3 - 1, ["test", "//..."], 2),
            (39 * 1024**3, ["test", "//...", "--test_output=errors"], 2),
            (30 * 1024**3, ["build", "--config=fmt-check", "//..."], 2),
            (19 * 1024**3, ["test", "//..."], 2),
        )
        for free_bytes, command, expected_status in cases:
            with self.subTest(free_bytes=free_bytes, command=command):
                record = self.root / f"bazel-{free_bytes}.json"
                result = subprocess.run(
                    [str(executable), f"--output_base={output_base}", *command],
                    env=self.base_env(
                        FAKE_BAZEL_RECORD=str(record),
                        SPITI_BAZEL_TEST_CPU_BRAND="Apple M3 Max",
                        SPITI_BAZEL_TEST_FREE_BYTES=str(free_bytes),
                    ),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(result.returncode, expected_status, result.stderr)
                self.assertEqual(record.exists(), expected_status == 0)
                if expected_status:
                    self.assertIn(f"refusing warm Bazel `{command[0]}`", result.stderr)
                    self.assertIn("below the 40 GiB reserve", result.stderr)
                    self.assertIn(f"{free_bytes:,} bytes", result.stderr)
                    self.assertIn("tools/worktree-rm", result.stderr)
                    self.assertIn("SPITI_BAZEL_SKIP_DISK_CHECK=1", result.stderr)

        self.assertEqual((output_base / "action_cache/action_cache.blaze").read_bytes(), b"warm-action-cache")

    def test_explicit_disk_override_still_allows_warm_reuse_below_floor(self) -> None:
        output_base = self.root / "warm-output"
        populate_warm_output_base(output_base)
        record = self.root / "bazel.json"
        result = subprocess.run(
            [str(self.ws / "tools/bazelw"), f"--output_base={output_base}", "test", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(record),
                SPITI_TEST_HOST_IS_M3="1",
                SPITI_BAZEL_TEST_FREE_BYTES=str(19 * 1024**3),
                SPITI_BAZEL_SKIP_DISK_CHECK="1",
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(record.exists())
        self.assertTrue((self.root / "global-slot" / "lock").exists())

    def test_explicit_output_base_and_symlinked_workspace_resolution(self) -> None:
        # Symlinked workspace must hash the same realpath as the target workspace.
        link_ws = self.root / "ws-symlink"
        link_ws.symlink_to(self.ws)
        ws_real = os.path.realpath(str(self.ws))
        ob = self.custom_our / hashlib.md5(ws_real.encode()).hexdigest()
        populate_warm_output_base(ob)

        rec_sym = self.root / "rec-sym.json"
        res_sym = subprocess.run(
            [str(link_ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", "build", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec_sym),
                SPITI_BAZEL_TEST_FREE_BYTES=str(45 * 1024**3),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_sym.returncode, 0, res_sym.stderr)
        self.assertTrue(rec_sym.exists())

        # Explicit --output_base pointing to a separate warm dir must also pass.
        explicit_ob = self.root / "explicit-ob"
        populate_warm_output_base(explicit_ob)
        rec_exp = self.root / "rec-exp.json"
        res_exp = subprocess.run(
            [
                str(self.ws / "tools/bazelw"),
                "--bazelrc",
                "/dev/null",
                f"--output_base={explicit_ob}",
                "build",
                "//...",
            ],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec_exp),
                SPITI_BAZEL_TEST_FREE_BYTES=str(45 * 1024**3),
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res_exp.returncode, 0, res_exp.stderr)
        self.assertTrue(rec_exp.exists())

    def test_cleanup_and_inspection_commands_always_pass_when_cold_and_low_space(self) -> None:
        for cmd in (["clean", "--expunge"], ["shutdown"], ["info", "output_base"], ["version"], ["query", "//..."]):
            rec = self.root / f"rec-{cmd[0]}.json"
            res = subprocess.run(
                [str(self.ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", *cmd],
                env=self.base_env(
                    FAKE_BAZEL_RECORD=str(rec),
                    SPITI_BAZEL_TEST_FREE_BYTES=str(5 * 1024**3),
                    SPITI_TEST_HOST_IS_M3="1",
                    SPITI_BAZEL_TEST_BUILD_SLOT=str(self.root / "missing-slot"),
                ),
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"{cmd} failed: {res.stderr}")
            self.assertTrue(rec.exists(), f"{cmd} did not invoke bazel")

    def test_non_m3_host_passes_through_unchanged(self) -> None:
        rec = self.root / "rec-non-m3.json"
        env = self.base_env(
            FAKE_BAZEL_RECORD=str(rec),
            SPITI_BAZEL_TEST_FREE_BYTES=str(5 * 1024**3),
            SPITI_TEST_HOST_IS_M3="0",
        )
        env.pop("SPITI_BAZEL_ADMISSION_FORCE", None)
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", "build", "//..."],
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(rec.exists())

    def test_allocating_commands_require_slot_even_when_disk_guard_is_disabled(self) -> None:
        for command in ("build", "coverage", "fetch", "mobile-install", "run", "test", "vendor"):
            with self.subTest(command=command):
                record = self.root / "unexpected.json"
                res = subprocess.run(
                    [str(self.ws / "tools/bazelw"), "--server_jvm_out", "info", command],
                    env=self.base_env(
                        FAKE_BAZEL_RECORD=str(record),
                        SPITI_TEST_HOST_IS_M3="1",
                        SPITI_BAZEL_TEST_BUILD_SLOT=str(self.root / "missing-slot"),
                        SPITI_BAZEL_SKIP_DISK_CHECK="1",
                    ),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn("could not start build-slot", res.stderr)
                self.assertFalse(record.exists())

    def test_bazel_waits_for_xcode_before_checking_disk_and_launching(self) -> None:
        ready = self.root / "xcode-running"
        release = self.root / "release-xcode"
        fake_xcode = self.root / "fake-xcodebuild"
        fake_xcode.write_text(
            """#!/usr/bin/env python3
import os, pathlib, time

pathlib.Path(os.environ["FAKE_XCODE_READY"]).touch()
release = pathlib.Path(os.environ["FAKE_XCODE_RELEASE"])
for _ in range(500):
    if release.exists():
        break
    time.sleep(0.02)
else:
    raise SystemExit("timed out waiting for fixture release")
""",
            encoding="utf-8",
        )
        fake_xcode.chmod(0o755)
        slot = os.environ.get("SPITI_TEST_INSTALLED_BUILD_SLOT", str(self.fake_slot))
        xcode_env = self.base_env(
            SPITI_XCODEBUILD_BIN=str(fake_xcode),
            SPITI_TEST_HOST_IS_M3="1",
            SPITI_XCODE_VERIFY_TEST_BUILD_SLOT=slot,
            SPITI_XCODE_VERIFY_CACHE_DIR=str(self.root / "xcode-cache"),
            SPITI_XCODE_VERIFY_ADMISSION_FORCE="1",
            SPITI_XCODE_VERIFY_TEST_FREE_BYTES=str(100 * 1024**3),
            FAKE_XCODE_READY=str(ready),
            FAKE_XCODE_RELEASE=str(release),
        )
        xcode_env.pop("SPITI_XCODE_VERIFY_CLEAN", None)
        record = self.root / "bazel.json"
        output_base = self.root / "output-base"
        argv = [f"--output_base={output_base}", "run", "//:example", "--", "value with spaces"]
        bazel_env = self.base_env(
            SPITI_TEST_HOST_IS_M3="1",
            SPITI_BAZEL_TEST_BUILD_SLOT=slot,
            SPITI_BAZEL_TEST_FREE_BYTES=str(50 * 1024**3),
            FAKE_BAZEL_RECORD=str(record),
            FAKE_BAZEL_READ_STDIN="1",
            FAKE_BAZEL_EXIT="17",
        )
        log = self.root / "bazel.stderr"
        xcode = subprocess.Popen(
            [sys.executable, str(RUN_TEST_WRAPPER), str(BAZELW.with_name("xcode-verify")), "build"],
            env=xcode_env,
        )
        bazel = None
        try:
            self.wait_for(lambda: ready.exists() or xcode.poll() is not None, "Xcode to start")
            self.assertTrue(ready.exists(), f"fixture Xcode exited with {xcode.returncode}")
            with log.open("w") as stderr:
                bazel = subprocess.Popen(
                    [str(self.ws / "tools/bazelw"), *argv],
                    env=bazel_env,
                    stdin=subprocess.PIPE,
                    stderr=stderr,
                    text=True,
                )
                self.wait_for(
                    lambda: "build-slot: waiting for" in log.read_text() or bazel.poll() is not None,
                    "Bazel to queue behind Xcode",
                )
                self.assertIn("build-slot: waiting for", log.read_text())
                self.assertIsNone(bazel.poll())
                self.assertFalse(record.exists())
                # Admission must see the cache as it exists on acquisition.
                populate_warm_output_base(output_base)
                release.touch()
                self.assertEqual(xcode.wait(timeout=10), 0)
                bazel.communicate(input="fixture input\n", timeout=10)
                self.assertEqual(bazel.returncode, 17, log.read_text())
        finally:
            release.touch()
            for process in (xcode, bazel):
                if process is not None and process.poll() is None:
                    process.kill()
                    process.wait(timeout=10)
                if process is not None and process.stdin is not None:
                    process.stdin.close()

        call = json.loads(record.read_text())
        self.assertEqual(call["argv"], argv)
        self.assertEqual(call["cwd"], str(self.ws.resolve()))
        self.assertEqual(call["stdin"], "fixture input\n")
        self.assertFalse(pathlib.Path(call["tmpdir"]).exists())

    def wait_for(self, condition, message: str) -> None:
        deadline = time.monotonic() + 5
        while not condition():
            if time.monotonic() >= deadline:
                self.fail(f"Timed out waiting for {message}")
            time.sleep(0.02)

    def test_bazel_client_inherits_default_sigpipe_disposition(self) -> None:
        fake_bazel = self.root / "fake-bazel-sigpipe"
        fake_bazel.write_text('#!/bin/sh\nkill -PIPE "$$"\nexit 91\n', encoding="utf-8")
        fake_bazel.chmod(0o755)
        for host_is_m3 in ("0", "1"):
            with self.subTest(host_is_m3=host_is_m3):
                result = subprocess.run(
                    [str(self.ws / "tools/bazelw"), "run", "//:example"],
                    env=self.base_env(
                        SPITI_BAZEL_BIN=str(fake_bazel),
                        SPITI_TEST_HOST_IS_M3=host_is_m3,
                        SPITI_BAZEL_SKIP_DISK_CHECK="1",
                    ),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(result.returncode, 128 + signal.SIGPIPE, result.stderr)

    def test_real_bazel_output_base_matches_formula_on_canonical_household(self) -> None:
        if os.environ.get("SPITI_BAZEL_REAL_OUTPUT_BASE_TEST") != "1":
            self.skipTest("Opt in with SPITI_BAZEL_REAL_OUTPUT_BASE_TEST=1")
        if sys.platform != "darwin" or not CANONICAL_HOUSEHOLD.is_dir() or not shutil.which("bazel"):
            self.skipTest("Requires macOS canonical household checkout and real bazel")
        real_ob = subprocess.check_output(
            ["bazel", "info", "output_base"],
            cwd=CANONICAL_HOUSEHOLD,
            text=True,
        ).strip()
        ws_real = os.path.realpath(str(CANONICAL_HOUSEHOLD))
        expected = str(
            pathlib.Path.home()
            / "Library"
            / "Caches"
            / "bazel"
            / f"_bazel_{getpass.getuser()}"
            / hashlib.md5(ws_real.encode("utf-8")).hexdigest()
        )
        self.assertEqual(real_ob, expected)


if __name__ == "__main__":
    unittest.main()
