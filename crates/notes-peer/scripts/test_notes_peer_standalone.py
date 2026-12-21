#!/usr/bin/env python3
"""Regression tests for standalone NotesPeer admission and process supervision."""

from __future__ import annotations

import fcntl
import importlib.util
import os
import pathlib
import select
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
STANDALONE = REPO_ROOT / "crates" / "notes-peer" / "scripts" / "notes-peer-standalone.py"
GIB = 1024**3
ADMITTED_ENTRY = (
    "import runpy, sys; "
    "entry = runpy.run_path(sys.argv[1]); "
    "raise SystemExit(entry['main'](sys.argv[2:], admitted=True, host_is_m3=True))"
)

STANDALONE_SPEC = importlib.util.spec_from_file_location("notes_peer_standalone", STANDALONE)
assert STANDALONE_SPEC is not None and STANDALONE_SPEC.loader is not None
STANDALONE_MODULE = importlib.util.module_from_spec(STANDALONE_SPEC)
STANDALONE_SPEC.loader.exec_module(STANDALONE_MODULE)


def write_executable(path: pathlib.Path, source: str) -> pathlib.Path:
    path.write_text(source, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def install_fake_build_slot(bin_dir: pathlib.Path) -> pathlib.Path:
    return write_executable(
        bin_dir / "build-slot",
        """#!/usr/bin/env python3
import fcntl, os, pathlib, signal, subprocess, sys

action, label_flag, _label, separator, *worker = sys.argv[1:]
assert (action, label_flag, separator) == ("run", "--label", "--")
state = pathlib.Path(os.environ["BUILD_SLOT_STATE_DIR"])
state.mkdir(parents=True, exist_ok=True)
with (state / "build.lock").open("a+") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    child = subprocess.Popen(worker, start_new_session=True)

    def forward(signum, _frame):
        try:
            os.killpg(child.pid, signum)
        except ProcessLookupError:
            pass

    for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(forwarded, forward)
    returncode = child.wait()
sys.exit(128 - returncode if returncode < 0 else returncode)
""",
    )


def install_fake_cargo(bin_dir: pathlib.Path) -> pathlib.Path:
    return write_executable(
        bin_dir / "cargo",
        """#!/usr/bin/env python3
import os, pathlib, signal, subprocess, sys

if "FAKE_TEST_EXIT" in os.environ:
    assert sys.argv[1] == "test"
    deps = pathlib.Path(os.environ["CARGO_TARGET_DIR"]) / "debug" / "deps"
    deps.mkdir(parents=True, exist_ok=True)
    (deps / "libnotes_peer-artifact.rlib").write_bytes(b"fixture")
    raise SystemExit(int(os.environ["FAKE_TEST_EXIT"]))

compiler = r'''import os, pathlib, signal, time
ready = pathlib.Path(os.environ["FAKE_COMPILER_READY"])
draining = pathlib.Path(os.environ["FAKE_COMPILER_DRAINING"])

def drain(signum, _frame):
    draining.write_text(str(signum), encoding="utf-8")
    time.sleep(float(os.environ.get("FAKE_COMPILER_DRAIN_SECONDS", "0.75")))
    raise SystemExit(128 + signum)

for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
    signal.signal(forwarded, drain)
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(1)
'''

def exit_promptly(signum, _frame):
    os._exit(128 + signum)

for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
    signal.signal(forwarded, exit_promptly)
child = subprocess.Popen([sys.executable, "-c", compiler])
sys.exit(child.wait())
""",
    )


class NotesPeerStandaloneTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        self.slot = install_fake_build_slot(self.bin_dir)
        install_fake_cargo(self.bin_dir)
        self.target = self.root / "cargo-target"
        self.slot_state = self.root / "slot-state"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env.update(
            PATH=f"{self.bin_dir}:{env.get('PATH', '')}",
            BUILD_SLOT_STATE_DIR=str(self.slot_state),
            NOTES_PEER_STANDALONE_CARGO_TARGET_DIR=str(self.target),
            SPITI_NOTES_PEER_BUILD_SLOT_BIN=str(self.slot),
            SPITI_NOTES_PEER_TEST_FREE_BYTES=str(80 * GIB),
        )
        env.update(extra)
        return env

    def command(self, *argv: str) -> list[str]:
        return [sys.executable, "-c", ADMITTED_ENTRY, str(STANDALONE), *argv]

    def slot_command(self, *argv: str) -> list[str]:
        return [
            str(self.slot),
            "run",
            "--label",
            "NotesPeer Standalone Test",
            "--",
            *self.command(*argv),
        ]

    def run_wrapper(
        self, *argv: str, env: dict[str, str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            self.command(*argv),
            env=env or self.env(),
            capture_output=True,
            text=True,
            timeout=5,
        )

    def wait_for(self, condition, message: str, timeout: float = 5.0) -> None:
        deadline = time.monotonic() + timeout
        while not condition():
            if time.monotonic() >= deadline:
                self.fail(f"Timed out waiting for {message}")
            time.sleep(0.01)

    def assert_lock_held(self, path: pathlib.Path) -> None:
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            with self.assertRaises(BlockingIOError, msg=f"Expected lock to remain held: {path}"):
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        finally:
            os.close(fd)

    def assert_lock_released(self, path: pathlib.Path) -> None:
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        finally:
            os.close(fd)

    def test_signals_retain_build_slot_and_cargo_lock_until_compiler_group_exits(self) -> None:
        for mode, argv in (
            ("test", ["--test"]),
            ("xcframework", [str(self.root / "output")]),
        ):
            for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
                with self.subTest(mode=mode, signal=signal.Signals(signum).name):
                    ready = self.root / f"{mode}-{signum}-ready"
                    draining = self.root / f"{mode}-{signum}-draining"
                    process = subprocess.Popen(
                        self.slot_command(*argv),
                        env=self.env(
                            FAKE_COMPILER_READY=str(ready),
                            FAKE_COMPILER_DRAINING=str(draining),
                        ),
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        text=True,
                    )
                    try:
                        self.wait_for(lambda: ready.exists() or process.poll() is not None, "compiler start")
                        if not ready.exists():
                            stdout, stderr = process.communicate(timeout=1)
                            self.fail(f"compiler did not start: {stdout}{stderr}")
                        process.send_signal(signum)
                        self.wait_for(lambda: draining.exists(), "compiler signal handling")
                        time.sleep(0.15)

                        self.assertIsNone(process.poll(), "admission exited while compiler group was live")
                        self.assert_lock_held(self.slot_state / "build.lock")
                        self.assert_lock_held(self.target.parent / f"{self.target.name}.lock")

                        stdout, stderr = process.communicate(timeout=5)
                        self.assertEqual(process.returncode, 128 + signum, stdout + stderr)
                        self.assert_lock_released(self.slot_state / "build.lock")
                        self.assert_lock_released(self.target.parent / f"{self.target.name}.lock")
                    finally:
                        if process.poll() is None:
                            process.kill()
                            process.wait(timeout=5)

    def test_warm_test_admission_requires_matching_successful_cargo_arguments(self) -> None:
        deps = self.target / "debug" / "deps"
        deps.mkdir(parents=True)
        (deps / "libnotes_peer-artifact.rlib").write_bytes(b"legacy artifact")
        headroom = {"SPITI_NOTES_PEER_TEST_FREE_BYTES": str(50 * GIB)}

        def probe(*args: str) -> subprocess.CompletedProcess[str]:
            return self.run_wrapper("--dry-run", "--test", *args, env=self.env(**headroom))

        def assert_cold(*args: str) -> None:
            result = probe(*args)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("refusing cold notes-peer Cargo test", result.stderr)

        assert_cold()
        feature_args = ("--no-default-features", "-Fbindgen")
        success = self.run_wrapper("--test", *feature_args, env=self.env(FAKE_TEST_EXIT="0"))
        self.assertEqual(success.returncode, 0, success.stderr)
        warm = probe(*feature_args, "--", "--nocapture")
        self.assertEqual(warm.returncode, 0, warm.stderr)
        for args in ((), ("--no-default-features",), ("--all-features",), ("--features=bindgen",)):
            with self.subTest(args=args):
                assert_cold(*args)

        artifact = deps / "libnotes_peer-artifact.rlib"
        artifact.write_bytes(b"")
        (deps / "libunrelated_crate-deadbeef.rlib").write_bytes(b"unrelated")
        assert_cold(*feature_args)
        failure = self.run_wrapper("--test", env=self.env(FAKE_TEST_EXIT="1"))
        self.assertEqual(failure.returncode, 1, failure.stderr)
        assert_cold()
        assert_cold(*feature_args)

    def test_cpu_brand_environment_cannot_bypass_m3_detection(self) -> None:
        env = self.env(SPITI_NOTES_PEER_TEST_CPU_BRAND="Apple M1 Max")
        with (
            mock.patch.dict(os.environ, env, clear=True),
            mock.patch.object(STANDALONE_MODULE, "is_m3_host", return_value=True) as detect,
            mock.patch.object(STANDALONE_MODULE, "enter_build_slot", return_value=73) as enter,
        ):
            returncode = STANDALONE_MODULE.main(["--dry-run", "--test"])

        self.assertEqual(returncode, 73)
        detect.assert_called_once_with(None)
        enter.assert_called_once()

    def test_dry_run_is_preserved_after_test_mode_flag(self) -> None:
        result = self.run_wrapper("--test", "--dry-run", "specific_test")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.strip(),
            "DRY-RUN: cargo test --locked -p notes-peer specific_test",
        )

        dry_run, test_mode, _out_dir, test_args = STANDALONE_MODULE.parse_cli(
            ["--test", "--", "--dry-run"]
        )
        self.assertFalse(dry_run)
        self.assertTrue(test_mode)
        self.assertEqual(test_args, ["--", "--dry-run"])

    def test_relative_xcframework_output_is_resolved_beneath_repository_root(self) -> None:
        _dry_run, test_mode, out_dir, _test_args = STANDALONE_MODULE.parse_cli(
            ["relative-output"]
        )
        self.assertFalse(test_mode)
        self.assertEqual(out_dir, (REPO_ROOT / "relative-output").resolve())

    def test_missing_tool_returns_shell_compatible_127_without_traceback(self) -> None:
        missing_bin = self.root / "missing-bin"
        missing_bin.mkdir()
        result = self.run_wrapper("--test", env=self.env(PATH=str(missing_bin)))
        self.assertEqual(result.returncode, 127)
        self.assertEqual(
            result.stderr.strip(),
            "notes-peer-standalone: cargo: command not found",
        )
        self.assertNotIn("Traceback", result.stderr)

    def test_private_lock_wait_reports_original_diagnostic(self) -> None:
        resolved_target = self.target.resolve()
        lock_path = resolved_target.parent / f"{resolved_target.name}.lock"
        lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        process = subprocess.Popen(
            self.command("--dry-run", "--test"),
            env=self.env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            assert process.stderr is not None
            ready, _writable, _exceptional = select.select([process.stderr], [], [], 5)
            self.assertTrue(ready, "timed out waiting for private-lock diagnostic")
            first_stderr = process.stderr.readline()
            self.assertEqual(
                first_stderr,
                f"build-standalone-xcframework.sh: waiting for lock ({lock_path})...\n",
            )
            self.assertIsNone(process.poll(), "wrapper exited instead of waiting for private lock")
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
            stdout, stderr = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 0, first_stderr + stderr)
            self.assertIn("DRY-RUN: cargo test --locked -p notes-peer", stdout)
        finally:
            try:
                fcntl.flock(lock_fd, fcntl.LOCK_UN)
            except OSError:
                pass
            os.close(lock_fd)
            if process.poll() is None:
                process.kill()
            process.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
