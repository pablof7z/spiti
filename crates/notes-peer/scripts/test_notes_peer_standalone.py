#!/usr/bin/env python3
"""Regression tests for standalone NotesPeer admission and process supervision."""

from __future__ import annotations

import fcntl
import os
import pathlib
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
STANDALONE = REPO_ROOT / "crates" / "notes-peer" / "scripts" / "notes-peer-standalone.py"
GIB = 1024**3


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

    for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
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

compiler = r'''import os, pathlib, signal, time
ready = pathlib.Path(os.environ["FAKE_COMPILER_READY"])
draining = pathlib.Path(os.environ["FAKE_COMPILER_DRAINING"])

def drain(signum, _frame):
    draining.write_text(str(signum), encoding="utf-8")
    time.sleep(float(os.environ.get("FAKE_COMPILER_DRAIN_SECONDS", "0.75")))
    raise SystemExit(128 + signum)

for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(forwarded, drain)
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(1)
'''

def exit_promptly(signum, _frame):
    os._exit(128 + signum)

for forwarded in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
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
            SPITI_NOTES_PEER_TEST_CPU_BRAND="Apple M3 Max",
            SPITI_NOTES_PEER_TEST_FREE_BYTES=str(80 * GIB),
        )
        env.update(extra)
        return env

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
                        [sys.executable, str(STANDALONE), *argv],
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

    def test_warm_test_admission_requires_nonempty_notes_peer_artifact(self) -> None:
        deps = self.target / "debug" / "deps"
        deps.mkdir(parents=True)
        (deps / "libunrelated_crate-deadbeef.rlib").write_bytes(b"reusable but unrelated")

        cold = subprocess.run(
            [sys.executable, str(STANDALONE), "--dry-run", "--test"],
            env=self.env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(50 * GIB)),
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertEqual(cold.returncode, 2, cold.stderr)
        self.assertIn("refusing cold notes-peer Cargo test", cold.stderr)

        # Standalone crate-type builds use this unhashed Cargo artifact name;
        # ordinary Cargo dependency builds may use libnotes_peer-<hash>.rlib.
        notes_peer = deps / "libnotes_peer.rlib"
        notes_peer.write_bytes(b"reusable NotesPeer artifact")
        warm = subprocess.run(
            [sys.executable, str(STANDALONE), "--dry-run", "--test"],
            env=self.env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(50 * GIB)),
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertEqual(warm.returncode, 0, warm.stderr)
        self.assertIn("DRY-RUN: cargo test --locked -p notes-peer", warm.stdout)

        notes_peer.write_bytes(b"")
        zero_byte = subprocess.run(
            [sys.executable, str(STANDALONE), "--dry-run", "--test"],
            env=self.env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(50 * GIB)),
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertEqual(zero_byte.returncode, 2, zero_byte.stderr)
        self.assertIn("refusing cold notes-peer Cargo test", zero_byte.stderr)

        (deps / "libnotes_peer-cafebabe.rmeta").write_bytes(b"hashed NotesPeer artifact")
        hashed = subprocess.run(
            [sys.executable, str(STANDALONE), "--dry-run", "--test"],
            env=self.env(SPITI_NOTES_PEER_TEST_FREE_BYTES=str(50 * GIB)),
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertEqual(hashed.returncode, 0, hashed.stderr)


if __name__ == "__main__":
    unittest.main()
