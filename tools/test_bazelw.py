#!/usr/bin/env python3
"""Exercise tools/bazelw admission and comma-target expansion without launching a real build."""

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
import unittest
from unittest import mock

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools import _host_admission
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


def make_fake_sira_home(directory: pathlib.Path) -> pathlib.Path:
    home = directory / "fake-home"
    sira_path = home / ".local" / "bin" / "sira"
    sira_path.parent.mkdir(parents=True, exist_ok=True)
    sira_path.write_text(
        """#!/usr/bin/env python3
import os, sys
if sys.argv[1:] == ["check-context"]:
    raise SystemExit(int(os.environ.get("FAKE_SIRA_CHECK_RC", "0")))
raise SystemExit(2)
""",
        encoding="utf-8",
    )
    sira_path.chmod(0o755)
    return home


def make_fake_workspace(base: pathlib.Path, name: str) -> pathlib.Path:
    ws = base / name
    tools_dir = ws / "tools"
    tools_dir.mkdir(parents=True)
    real = tools_dir / "bazelw-real"
    shutil.copy2(BAZELW, real)
    shutil.copy2(BAZELW.with_name("_host_admission.py"), tools_dir)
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
        with mock.patch.object(_host_admission.sys, "platform", "darwin"):
            for error in (OSError("probe unavailable"), subprocess.CalledProcessError(1, "sysctl")):
                with self.subTest(error=error), mock.patch.object(
                    _host_admission.subprocess, "check_output", side_effect=error
                ):
                    self.assertTrue(_host_admission.is_m3_host(None))
            for brand in ("", "unknown", "Apple M3 Max"):
                with self.subTest(brand=brand), mock.patch.object(
                    _host_admission.subprocess, "check_output", return_value=brand
                ):
                    self.assertTrue(_host_admission.is_m3_host(None))
            for brand in ("Apple M1 Pro", "Apple M2", "Apple M4 Max", "Intel(R) Core(TM)"):
                with self.subTest(brand=brand), mock.patch.object(
                    _host_admission.subprocess, "check_output", return_value=brand
                ):
                    self.assertFalse(_host_admission.is_m3_host(None))

    def test_require_sira_slot_skips_non_m3_and_formats_m3_error(self) -> None:
        self.assertEqual(
            _host_admission.require_sira_slot("tools/test", host_is_m3=False),
            0,
        )
        fake_res = subprocess.CompletedProcess(["sira", "check-context"], returncode=1)
        with mock.patch.object(_host_admission.subprocess, "run", return_value=fake_res):
            rc = _host_admission.require_sira_slot(
                "tools/bazelw run //:app",
                host_is_m3=True,
                interactive=True,
                claim="spiti.xcode",
            )
        self.assertEqual(rc, 2)


class BazelwAdmissionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.fake_bazel = make_fake_bazel(self.root)
        self.ws = make_fake_workspace(self.root, "ws")
        self.custom_our = self.root / "bazel-user-root"
        self.custom_our.mkdir()
        self.fake_home = make_fake_sira_home(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["HOME"] = str(self.fake_home)
        env["FAKE_SIRA_CHECK_RC"] = "0"
        env["SPITI_BAZEL_BIN"] = str(self.fake_bazel)
        env["SPITI_BAZEL_MIN_COLD_FREE_GB"] = "60"
        env.pop("SPITI_BAZEL_TEST_FREE_BYTES", None)
        env["SPITI_TEST_HOST_IS_M3"] = "1"
        env["CC"] = "/usr/bin/cc"
        env["SDKROOT"] = str(self.root / "fake-sdk")
        env.update(extra)
        return env

    def test_m3_outside_sira_fails_with_exact_sira_command(self) -> None:
        for command in ("build", "coverage", "fetch", "mobile-install", "run", "test", "vendor"):
            with self.subTest(command=command):
                record = self.root / f"unexpected-{command}.json"
                res = subprocess.run(
                    [str(self.ws / "tools/bazelw"), "--server_jvm_out", "info", command, "//..."],
                    env=self.base_env(
                        FAKE_BAZEL_RECORD=str(record),
                        SPITI_TEST_HOST_IS_M3="1",
                        FAKE_SIRA_CHECK_RC="1",
                    ),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn('sira run --task "<task>" --action "<action>"', res.stderr)
                if command == "run":
                    self.assertIn("--interactive", res.stderr)
                else:
                    self.assertNotIn("--interactive", res.stderr)
                self.assertFalse(record.exists())

    def test_comma_separated_target_expansion(self) -> None:
        module = load_wrapper(BAZELW, "_bazelw_comma_test")
        self.assertEqual(
            module.expand_comma_targets(["test", "//a,//b,//c", "--test_output=errors"]),
            ["test", "//a", "//b", "//c", "--test_output=errors"],
        )
        self.assertEqual(
            module.expand_comma_targets(["run", "//:app", "--", "foo,bar", "//not,expanded"]),
            ["run", "//:app", "--", "foo,bar", "//not,expanded"],
        )
        self.assertEqual(
            module.expand_comma_targets(["test", "--test_filter=a,b", "//crates/a,:b"]),
            ["test", "--test_filter=a,b", "//crates/a", ":b"],
        )

        rec = self.root / "comma-rec.json"
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), "test", "//a,//b,//c"],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec),
                SPITI_TEST_HOST_IS_M3="0",
            ),
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(rec.read_text())["argv"], ["test", "//a", "//b", "//c"])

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

        self.assertEqual((output_base / "action_cache/action_cache.blaze").read_bytes(), b"warm-action-cache")

    def test_explicit_output_base_and_symlinked_workspace_resolution(self) -> None:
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
                    FAKE_SIRA_CHECK_RC="1",
                ),
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"{cmd} failed: {res.stderr}")
            self.assertTrue(rec.exists(), f"{cmd} did not invoke bazel")

    def test_non_m3_host_passes_through_unchanged(self) -> None:
        rec = self.root / "rec-non-m3.json"
        res = subprocess.run(
            [str(self.ws / "tools/bazelw"), f"--output_user_root={self.custom_our}", "build", "//..."],
            env=self.base_env(
                FAKE_BAZEL_RECORD=str(rec),
                SPITI_BAZEL_TEST_FREE_BYTES=str(5 * 1024**3),
                SPITI_TEST_HOST_IS_M3="0",
                FAKE_SIRA_CHECK_RC="1",
            ),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(rec.exists())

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
                        SPITI_BAZEL_TEST_FREE_BYTES=str(80 * 1024**3),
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
