"""Shared infrastructure for the unified Spiti+ Mac GUI verification & benchmark harness."""

from __future__ import annotations

import datetime
import json
import plistlib
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
HARNESS_DIR = Path(__file__).resolve().parent
DRIVER_SRC = HARNESS_DIR / "SpitiUIDriver.swift"
HUD_SRC = HARNESS_DIR / "BenchCountdownHUD.swift"
DRIVER_APP = Path.home() / "Applications" / "Spiti UI Driver.app"
BUNDLED_HUD_BIN = DRIVER_APP / "Contents" / "MacOS" / "BenchCountdownHUD"
BIN_CACHE = Path("/tmp/spiti-ui-driver-bin")
HUD_BIN_CACHE = BIN_CACHE / "BenchCountdownHUD"
EVIDENCE_ROOT = Path("/tmp/spiti-mac-evidence")


def utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def mono_ms() -> int:
    return int(round(time.monotonic() * 1000.0))


def git_rev(short: bool = False) -> str:
    cmd = ["git", "rev-parse", "--short", "HEAD"] if short else ["git", "rev-parse", "HEAD"]
    res = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
    return res.stdout.strip() if res.returncode == 0 else "unknown"


def install_driver(identity: str) -> None:
    """Compile and codesign ~/Applications/Spiti UI Driver.app from SpitiUIDriver.swift."""
    DRIVER_APP.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".spiti-ui-driver-", dir=DRIVER_APP.parent) as stage:
        app = Path(stage) / DRIVER_APP.name
        contents = app / "Contents"
        executable = contents / "MacOS" / "SpitiUIDriver"
        executable.parent.mkdir(parents=True)
        with (contents / "Info.plist").open("wb") as file:
            plistlib.dump({
                "CFBundleName": "Spiti UI Driver",
                "CFBundleIdentifier": "app.pfer.spiti.ui-driver",
                "CFBundleExecutable": executable.name,
                "CFBundlePackageType": "APPL",
                "CFBundleVersion": "1",
                "LSBackgroundOnly": True,
            }, file)
        subprocess.run([
            "xcrun", "swiftc", "-O", str(DRIVER_SRC), "-o", str(executable),
            "-framework", "AppKit",
            "-framework", "ApplicationServices",
            "-framework", "CoreGraphics",
            "-framework", "QuartzCore",
        ], check=True)
        if HUD_SRC.is_file():
            hud_exec = contents / "MacOS" / "BenchCountdownHUD"
            subprocess.run([
                "xcrun", "swiftc", "-O", str(HUD_SRC), "-o", str(hud_exec),
                "-framework", "AppKit",
                "-framework", "ApplicationServices",
                "-framework", "CoreGraphics",
            ], check=True)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, str(app)], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True)
        previous = Path(stage) / "previous.app"
        if DRIVER_APP.exists():
            DRIVER_APP.rename(previous)
        try:
            app.rename(DRIVER_APP)
        except OSError:
            if previous.exists():
                previous.rename(DRIVER_APP)
            raise
    print(f"[harness] Installed {DRIVER_APP}")
    print("[harness] Enable Spiti UI Driver in System Settings → Privacy & Security → Accessibility and Input Monitoring.")


def compile_driver() -> Path:
    if DRIVER_APP.is_dir():
        return DRIVER_APP
    raise RuntimeError(
        f"Missing {DRIVER_APP}. Run `tools/verify-harness/spiti-mac-harness --install-driver SIGNING_IDENTITY` on this Mac."
    )


def compile_hud() -> Path:
    if BUNDLED_HUD_BIN.is_file():
        return BUNDLED_HUD_BIN
    if not HUD_SRC.is_file():
        raise RuntimeError(f"Missing countdown HUD source: {HUD_SRC}")
    if HUD_BIN_CACHE.is_file() and HUD_BIN_CACHE.stat().st_mtime >= HUD_SRC.stat().st_mtime:
        return HUD_BIN_CACHE
    HUD_BIN_CACHE.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcrun", "swiftc", "-O", str(HUD_SRC), "-o", str(HUD_BIN_CACHE),
        "-framework", "AppKit",
        "-framework", "ApplicationServices",
        "-framework", "CoreGraphics",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(
            f"Failed to compile countdown HUD (reinstall driver via --install-driver to bundle it):\n{res.stderr}"
        )
    return HUD_BIN_CACHE


def run_driver_raw(driver_bin: Path, args: list[str], timeout: float = 120.0) -> subprocess.CompletedProcess:
    if driver_bin.suffix == ".app" and driver_bin.is_dir():
        with tempfile.TemporaryDirectory(prefix="spiti-ui-driver-") as directory:
            stdout, stderr, status = (Path(directory) / name for name in ("stdout", "stderr", "status"))
            stdout.touch()
            stderr.touch()
            launch = subprocess.run([
                "/usr/bin/open", "-g", "-j", "-n", "-W", "-a", str(driver_bin),
                "--stdout", str(stdout), "--stderr", str(stderr),
                "--env", f"SPITI_UI_DRIVER_STATUS={status}", "--args", *args,
            ], capture_output=True, text=True, timeout=timeout)
            out = stdout.read_text(encoding="utf-8", errors="replace")
            err = stderr.read_text(encoding="utf-8", errors="replace")
            if status.is_file():
                raw = status.read_text(encoding="utf-8", errors="replace").strip()
                if raw:
                    try:
                        return subprocess.CompletedProcess(args, int(raw), out, err)
                    except ValueError:
                        pass
            if launch.returncode != 0:
                return subprocess.CompletedProcess(args, launch.returncode, out, err or launch.stderr)
            return subprocess.CompletedProcess(
                args, 1, out, err or launch.stderr or "UI driver exited without reporting a status."
            )
    return subprocess.run([str(driver_bin)] + args, capture_output=True, text=True, timeout=timeout)


def run_driver(driver_bin: Path, args: list[str], timeout: float = 120.0) -> tuple[int, dict | str]:
    res = run_driver_raw(driver_bin, args, timeout=timeout)
    out = res.stdout.strip()
    if not out:
        return res.returncode, {} if res.returncode == 0 else (res.stderr.strip() or {})
    try:
        return res.returncode, json.loads(out)
    except Exception:
        lines = [ln.strip() for ln in out.splitlines() if ln.strip()]
        if lines:
            try:
                return res.returncode, json.loads(lines[-1])
            except Exception:
                pass
        return res.returncode, out or res.stderr.strip()


def screenshot(driver_bin: Path, pid: int, path: Path) -> bool:
    code, _ = run_driver(driver_bin, ["--screenshot", "--pid", str(pid), "--out", str(path)], timeout=15.0)
    return code == 0 and path.exists()


def verify_mac_ready(driver_bin: Path, min_idle_s: float = 120.0, enforce_idle: bool = True) -> dict:
    code, preflight = run_driver(driver_bin, ["--preflight"])
    if (
        code != 0
        or not isinstance(preflight, dict)
        or not preflight.get("ready")
        or (enforce_idle and preflight.get("hid_idle_s", 0) < min_idle_s)
    ):
        raise RuntimeError(f"Mac GUI preflight failed: {preflight}")
    print(f"[harness] Preflight OK: {json.dumps(preflight)}", flush=True)
    return preflight


def probe_m1() -> tuple[bool, str]:
    """Check if M1-laptop.local is reachable, unlocked, awake, and AX-trusted via Sira."""
    cmd = [
        "sira", "run", "--host", "m1",
        "--task", "Spiti Mac Harness",
        "--action", "Probe M1 preflight",
        "--",
        "tools/verify-harness/spiti-mac-harness", "--preflight",
    ]
    try:
        res = subprocess.run(
            cmd,
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
            timeout=60,
        )
    except Exception as e:
        return False, f"sira probe failed: {e}"
    for raw_line in reversed(res.stdout.splitlines()):
        line = raw_line.strip()
        if not line.startswith("{"):
            continue
        try:
            parsed = json.loads(line)
        except Exception:
            continue
        if isinstance(parsed, dict) and "ready" in parsed:
            if res.returncode == 0 and parsed.get("ready") is True:
                return True, line
            return False, line
    out = res.stdout.strip()
    return False, out or res.stderr.strip() or f"sira exit {res.returncode}"


class FloatingHUD:
    """Manages the external non-activating floating countdown/ETA HUD child process."""

    def __init__(self, hud_bin: Path):
        self.hud_bin = hud_bin
        self.proc: subprocess.Popen | None = None
        self.action: dict | None = None
        self.paused: bool = False
        self._reader_thread: threading.Thread | None = None

    def start(self) -> None:
        self.proc = subprocess.Popen(
            [str(self.hud_bin)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        self._reader_thread = threading.Thread(target=self._read_actions, daemon=True)
        self._reader_thread.start()

    def _read_actions(self) -> None:
        assert self.proc and self.proc.stdout
        for line in self.proc.stdout:
            line = line.strip()
            if not line:
                continue
            try:
                parsed = json.loads(line)
                act = parsed.get("action")
                if act == "pause":
                    self.paused = True
                elif act == "resume":
                    self.paused = False
                else:
                    self.action = parsed
            except Exception:
                pass

    def send(self, payload: dict) -> None:
        if self.proc and self.proc.poll() is None and self.proc.stdin:
            try:
                self.proc.stdin.write(json.dumps(payload) + "\n")
                self.proc.stdin.flush()
            except BrokenPipeError:
                pass

    def close(self) -> None:
        if self.proc and self.proc.poll() is None:
            self.send({"phase": "done"})
            try:
                if self.proc.stdin:
                    self.proc.stdin.close()
                self.proc.wait(timeout=2)
            except Exception:
                self.proc.kill()


class HUDDismissed(Exception):
    def __init__(self, exit_code: int, message: str):
        super().__init__(message)
        self.exit_code = exit_code


def wait_for_hud_countdown(
    driver_bin: Path,
    hud: FloatingHUD,
    title: str,
    countdown_s: int,
    est_run_secs: int,
) -> None:
    hud.start()
    rem = max(0, countdown_s)
    while rem > 0:
        if hud.action:
            break
        if hud.paused:
            hud.send({
                "phase": "paused",
                "title": title,
                "detail": "Paused — press F1 or ⌃⌥P to resume",
            })
            time.sleep(0.25)  # timer-allow: HUD countdown tick while user paused
            continue
        idle_res = run_driver_raw(driver_bin, ["--hid-idle"])
        if idle_res.returncode != 0:
            idle_s = 0.0
        else:
            try:
                idle_s = float(idle_res.stdout.strip().splitlines()[-1])
            except Exception:
                idle_s = 0.0
        if idle_s < 2.0:
            rem = max(1, countdown_s)
            hud.send({
                "phase": "idle_wait",
                "title": title,
                "detail": "Waiting for you to pause typing/mouse…",
                "progress": 0,
            })
            time.sleep(0.5)  # timer-allow: HUD idle-wait poll before taking focus
            continue
        hud.send({
            "phase": "countdown",
            "title": title,
            "remaining": rem,
            "eta": est_run_secs,
            "progress": (countdown_s - rem) / max(1, countdown_s),
        })
        time.sleep(1.0)  # timer-allow: 1s HUD countdown tick
        rem -= 1
    if hud.action:
        act = hud.action.get("action")
        hud.close()
        if act == "snooze":
            secs = hud.action.get("seconds", 300)
            raise HUDDismissed(75, f"Snoozed by user for {secs}s.")
        raise HUDDismissed(76, "Cancelled by user.")
    hud.send({
        "phase": "running",
        "title": title,
        "detail": "Hands off — driving Spiti+…",
        "eta": est_run_secs,
        "progress": 0.1,
    })


def build_mac_catalyst_app(
    derived_data: Path | None,
    export_app_path: Path | None = None,
    build_config: str = "Debug-O",
    editor_probe: bool = False,
) -> Path:
    is_release = build_config == "Release"
    xcode_config = "Release" if is_release else "Debug"
    products_dir = "Release-maccatalyst" if is_release else "Debug-maccatalyst"
    extra_flags = [] if is_release else ["SWIFT_OPTIMIZATION_LEVEL=-O"]
    if is_release and editor_probe:
        extra_flags.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SPITI_EDITOR_PERF")

    if derived_data is not None:
        cmd = [
            "xcodebuild",
            "build",
            "-project", str(REPO_ROOT / "apps/ios/Spiti.xcodeproj"),
            "-scheme", "Spiti",
            "-configuration", xcode_config,
            "-destination", "platform=macOS,variant=Mac Catalyst",
            "-derivedDataPath", str(derived_data),
            *extra_flags,
            "CODE_SIGNING_ALLOWED=NO",
        ]
        print(f"[harness] Building Mac Catalyst Spiti.app ({build_config}, explicit DD={derived_data})...", flush=True)
        expected_app = derived_data / f"Build/Products/{products_dir}/Spiti.app"
    else:
        assert export_app_path is not None
        cmd = [
            str(REPO_ROOT / "tools/xcode-verify"),
            "--export-product", f"{products_dir}/Spiti.app={export_app_path}",
            "build",
            "-project", str(REPO_ROOT / "apps/ios/Spiti.xcodeproj"),
            "-scheme", "Spiti",
            "-configuration", xcode_config,
            "-destination", "platform=macOS,variant=Mac Catalyst",
            *extra_flags,
            "CODE_SIGNING_ALLOWED=NO",
        ]
        print(f"[harness] Building Mac Catalyst Spiti.app ({build_config}, warm queue via tools/xcode-verify)...", flush=True)
        expected_app = export_app_path
    res = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        err_lines = [
            line for line in res.stdout.splitlines() + res.stderr.splitlines()
            if "error:" in line.lower() or "undefined symbol" in line.lower() or "ld:" in line.lower()
        ][-30:]
        tail = "\n".join(err_lines + ["--- tail ---"] + res.stdout.splitlines()[-25:] + res.stderr.splitlines()[-15:])
        raise RuntimeError(f"xcodebuild failed (exit {res.returncode}):\n{tail}")
    if not expected_app.exists():
        raise RuntimeError(f"Built app not found at {expected_app}")
    return expected_app


def stop_process(process: subprocess.Popen | None) -> None:
    if process is not None and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
