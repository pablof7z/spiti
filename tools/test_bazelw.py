#!/usr/bin/env python3
"""Unit and real-Bazel resolution tests for tools/bazelw M3 cold-build admission guard."""

from __future__ import annotations

import getpass
import hashlib
import json
import os
import pathlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
BAZELW = REPO_ROOT / "tools" / "bazelw"
CANONICAL_HOUSEHOLD = pathlib.Path("/Users/pablofernandez/Work/household")


def make_fake_bazel(directory: pathlib.Path) -> pathlib.Path:
    script = directory / "fake-bazel.py"
    script.write_text(
        """#!/usr/bin/env python3
import json, os, pathlib, sys
rec = os.environ.get("FAKE_BAZEL_RECORD")
if rec:
    pathlib.Path(rec).write_text(json.dumps({"argv": sys.argv[1:], "cwd": os.getcwd()}))
""",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    return script


def make_fake_workspace(base: pathlib.Path, name: str) -> pathlib.Path:
    ws = base / name
    tools_dir = ws / "tools"
    tools_dir.mkdir(parents=True)
    dst = tools_dir / "bazelw"
    shutil.copy2(BAZELW, dst)
    dst.chmod(dst.stat().st_mode | stat.S_IXUSR)
    return ws


def populate_warm_output_base(ob: pathlib.Path) -> None:
    ac = ob / "action_cache"
    ac.mkdir(parents=True, exist_ok=True)
    (ac / "action_cache.blaze").write_bytes(b"warm-action-cache")
    bin_dir = ob / "execroot" / "_main" / "bazel-out" / "darwin_arm64-fastbuild" / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    (bin_dir / "spiti").write_bytes(b"binary")


class BazelwAdmissionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.fake_bazel = make_fake_bazel(self.root)
        self.ws = make_fake_workspace(self.root, "ws")
        self.custom_our = self.root / "bazel-user-root"
        self.custom_our.mkdir()

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["SPITI_BAZEL_BIN"] = str(self.fake_bazel)
        env["SPITI_BAZEL_ADMISSION_FORCE"] = "1"
        env["SPITI_BAZEL_MIN_COLD_FREE_GB"] = "60"
        env.pop("SPITI_BAZEL_SKIP_DISK_CHECK", None)
        env.pop("SPITI_BAZEL_TEST_FREE_BYTES", None)
        env.pop("SPITI_BAZEL_TEST_CPU_BRAND", None)
        env.update(extra)
        return env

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

    def test_genuinely_warm_output_base_passes_through_below_reserve(self) -> None:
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
                SPITI_BAZEL_TEST_FREE_BYTES=str(30 * 1024**3),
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
                SPITI_BAZEL_TEST_FREE_BYTES=str(30 * 1024**3),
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
            SPITI_BAZEL_TEST_CPU_BRAND="Apple M1 Pro",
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

    def test_real_bazel_output_base_matches_formula_on_canonical_household(self) -> None:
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
