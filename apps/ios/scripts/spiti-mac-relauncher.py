#!/usr/bin/env python3
"""Graceful Mac Catalyst deploy stager & loopback relauncher for Spiti+.

Bridges the macOS App Sandbox + TCC boundary cleanly:
- External state lives in ~/.spiti/mac-restart/ (never inside ~/Library/Containers/).
- Changelogs are real Spiti+ notes (e.g. /projects/spiti/changelog/YYYY-MM/DD-<slug> in Personal);
  this helper tracks only their logical paths in pending.json / applied.json.
- Spiti+.app (via SpitiMacRelauncherPlugin) communicates over 127.0.0.1 loopback HTTP.
- Deploy notifications use Darwin notifications (/usr/bin/notifyutil -p) for zero polling.
- Bundle swaps use macOS renamex_np(..., RENAME_SWAP) under flock serialization.
"""

from __future__ import annotations

import argparse
import ctypes
import datetime
import fcntl
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import socket as pysocket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

DEFAULT_PORT = 47291
DEFAULT_GROUP = "personal"
CHANGELOG_ROOT_PATH = "/projects/spiti/changelog"
SINCE_LAST_LAUNCH_PATH = "/projects/spiti/changelog/since-last-launch"
DARWIN_NOTIFICATION_NAME = "app.pfer.spiti.restart-requested"
LAUNCH_AGENT_LABEL = "app.pfer.spiti.relauncher"
RENAME_SWAP = 0x00000002

_libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
_libc.renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
_libc.renamex_np.restype = ctypes.c_int


def state_dir() -> pathlib.Path:
    override = os.environ.get("SPITI_MAC_RESTART_DIR")
    path = pathlib.Path(override).expanduser() if override else pathlib.Path.home() / ".spiti" / "mac-restart"
    path.mkdir(parents=True, exist_ok=True)
    return path


def target_app_path() -> pathlib.Path:
    override = os.environ.get("SPITI_MAC_APP_PATH")
    return pathlib.Path(override).expanduser() if override else pathlib.Path.home() / "Applications" / "Spiti+.app"


def staged_app_path(target: pathlib.Path | None = None) -> pathlib.Path:
    t = target or target_app_path()
    return t.parent / f".{t.name}.staged"


def server_port() -> int:
    return int(os.environ.get("SPITI_MAC_RESTART_PORT", str(DEFAULT_PORT)))


def pending_json_path() -> pathlib.Path:
    return state_dir() / "pending.json"


def applied_json_path() -> pathlib.Path:
    return state_dir() / "applied.json"


def lock_file_path() -> pathlib.Path:
    return state_dir() / "deploy.lock"


def normalize_changelog_path(raw: str) -> str:
    cleaned = raw.strip()
    if cleaned.lower().endswith(".md"):
        cleaned = cleaned[:-3]
    cleaned = cleaned.strip("/")
    if not cleaned:
        return ""
    return f"/{cleaned}"


def merge_unique_paths(existing: list[str], incoming: list[str]) -> list[str]:
    merged: list[str] = []
    seen: set[str] = set()
    for raw in [*existing, *incoming]:
        norm = normalize_changelog_path(str(raw))
        if not norm:
            continue
        key = norm.lower()
        if key not in seen:
            seen.add(key)
            merged.append(norm)
    return merged


@contextmanager
def deploy_lock():
    lock_path = lock_file_path()
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with open(lock_path, "a+") as f:
        fcntl.flock(f.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(f.fileno(), fcntl.LOCK_UN)


def _empty_pending() -> dict[str, Any]:
    return {
        "generation": 0,
        "requestedAt": None,
        "stagedBuild": None,
        "group": DEFAULT_GROUP,
        "changelogPaths": [],
    }


def read_pending() -> dict[str, Any]:
    path = pending_json_path()
    if not path.exists():
        return _empty_pending()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            raise ValueError("pending.json root must be object")
        return {
            "generation": int(data.get("generation") or 0),
            "requestedAt": data.get("requestedAt"),
            "stagedBuild": data.get("stagedBuild"),
            "group": str(data.get("group") or DEFAULT_GROUP).strip() or DEFAULT_GROUP,
            "changelogPaths": merge_unique_paths([], list(data.get("changelogPaths") or [])),
        }
    except Exception:
        return _empty_pending()


def read_applied() -> dict[str, Any] | None:
    path = applied_json_path()
    if not path.exists():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return None
        paths = merge_unique_paths([], list(data.get("changelogPaths") or []))
        if not paths:
            return None
        return {
            "group": str(data.get("group") or DEFAULT_GROUP).strip() or DEFAULT_GROUP,
            "changelogPaths": paths,
            "sinceLastLaunchPath": str(data.get("sinceLastLaunchPath") or SINCE_LAST_LAUNCH_PATH),
        }
    except Exception:
        return None


def write_json_atomic(path: pathlib.Path, payload: dict[str, Any]) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def render_since_last_launch_note(changelog_paths: list[str]) -> str:
    view_spec = {
        "title": "Changes Since Last Launch",
        "viewAs": "notes",
        "notesLayout": "list",
        "sort": "-createdAt",
        "rowProperties": ["author", "created_at"],
        "where": {
            "all": [
                ["path", "in", changelog_paths],
            ]
        },
    }
    return (
        "# Changes Since Last Launch\n\n"
        "Updates applied since Spiti+ last restarted.\n\n"
        "```spiti-view\n"
        f"{json.dumps(view_spec, indent=2)}\n"
        "```\n"
    )


_RECENT_CHANGELOG_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})-(.+)$")


def plan_changelog_archives(
    paths: list[str],
    changelog_root: str = CHANGELOG_ROOT_PATH,
    today: datetime.date | None = None,
) -> list[tuple[str, str]]:
    """Return `(src, dst)` moves for flat `YYYY-MM-DD-<slug>` changelog notes strictly older than yesterday.

    Today's and yesterday's notes remain directly under `changelog_root` so they show up on the tree;
    older notes move into `<changelog_root>/YYYY-MM/DD-<slug>`.
    """
    root = normalize_changelog_path(changelog_root)
    prefix = f"{root}/"
    ref_today = today or datetime.date.today()
    cutoff = ref_today - datetime.timedelta(days=1)
    moves: list[tuple[str, str]] = []
    for raw in paths:
        norm = normalize_changelog_path(raw)
        if not norm.startswith(prefix):
            continue
        rel = norm[len(prefix):]
        if "/" in rel:
            continue
        match = _RECENT_CHANGELOG_RE.match(rel)
        if not match:
            continue
        year_s, month_s, day_s, slug = match.groups()
        try:
            entry_date = datetime.date(int(year_s), int(month_s), int(day_s))
        except ValueError:
            continue
        if entry_date < cutoff:
            dst = f"{root}/{year_s}-{month_s}/{day_s}-{slug}"
            moves.append((norm, dst))
    return moves


def archive_old_changelogs(
    group: str = DEFAULT_GROUP,
    changelog_root: str = CHANGELOG_ROOT_PATH,
    today: datetime.date | None = None,
) -> list[tuple[str, str]]:
    if os.environ.get("SPITI_MAC_RESTART_SKIP_SPITI_SYNC") == "1":
        return []
    spiti_bin = shutil.which("spiti") or str(pathlib.Path.home() / ".local" / "bin" / "spiti")
    if not os.path.exists(spiti_bin):
        return []
    root_arg = normalize_changelog_path(changelog_root).lstrip("/")
    try:
        ls_proc = subprocess.run(
            [spiti_bin, "ls", root_arg, "-g", group],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if ls_proc.returncode != 0:
            return []
        planned = plan_changelog_archives(ls_proc.stdout.splitlines(), changelog_root=changelog_root, today=today)
        moved: list[tuple[str, str]] = []
        for src, dst in planned:
            mv_proc = subprocess.run(
                [spiti_bin, "mv", src.lstrip("/"), dst.lstrip("/"), "-g", group],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if mv_proc.returncode == 0:
                moved.append((src, dst))
        return moved
    except Exception as exc:
        print(f"[relauncher] failed archiving old changelogs: {exc}", file=sys.stderr, flush=True)
        return []


def update_since_last_launch_view(group: str, changelog_paths: list[str]) -> None:
    if os.environ.get("SPITI_MAC_RESTART_SKIP_SPITI_SYNC") == "1":
        return
    if len(changelog_paths) <= 2:
        return
    spiti_bin = shutil.which("spiti") or str(pathlib.Path.home() / ".local" / "bin" / "spiti")
    if not os.path.exists(spiti_bin):
        return
    logical_key = SINCE_LAST_LAUNCH_PATH.lstrip("/")
    patch = {
        logical_key: {
            "content": render_since_last_launch_note(changelog_paths),
            "properties": {
                "short-description": "Changelog notes applied since last Spiti+ launch",
            },
        }
    }
    try:
        subprocess.run(
            [spiti_bin, "apply", "-g", group],
            input=json.dumps(patch),
            text=True,
            capture_output=True,
            timeout=5,
            check=False,
        )
    except Exception as exc:
        print(f"[relauncher] failed updating {SINCE_LAST_LAUNCH_PATH}: {exc}", file=sys.stderr, flush=True)


def app_executable_match_pattern(target: pathlib.Path) -> str:
    return str(target / "Contents" / "MacOS" / "Spiti")


def running_app_pids(target: pathlib.Path | None = None) -> list[int]:
    t = target or target_app_path()
    pattern = app_executable_match_pattern(t)
    proc = subprocess.run(
        ["ps", "-axo", "pid=,command="],
        capture_output=True,
        text=True,
        check=False,
    )
    pids: list[int] = []
    for line in proc.stdout.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        parts = stripped.split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        cmd = parts[1]
        if pid != os.getpid() and pattern in cmd:
            pids.append(pid)
    return pids


def is_app_running(target: pathlib.Path | None = None) -> bool:
    return len(running_app_pids(target)) > 0


def atomic_swap_app(staged: pathlib.Path, target: pathlib.Path) -> None:
    if not staged.exists():
        return
    lsregister = (
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
        "LaunchServices.framework/Support/lsregister"
    )
    has_lsregister = os.path.exists(lsregister)
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        rc = _libc.renamex_np(
            os.fsencode(str(staged)),
            os.fsencode(str(target)),
            RENAME_SWAP,
        )
        if rc != 0:
            err = ctypes.get_errno()
            raise OSError(err, os.strerror(err), str(staged), None, str(target))
        old_trash = target.parent / f".{target.name}.old.{os.getpid()}"
        os.rename(staged, old_trash)
        if has_lsregister:
            subprocess.run([lsregister, "-u", str(old_trash)], capture_output=True, check=False)
            subprocess.run([lsregister, "-u", str(staged)], capture_output=True, check=False)
        shutil.rmtree(old_trash, ignore_errors=True)
    else:
        os.rename(staged, target)
        if has_lsregister:
            subprocess.run([lsregister, "-u", str(staged)], capture_output=True, check=False)

    if has_lsregister:
        if os.environ.get("SPITI_MAC_RESTART_NO_LAUNCHD") != "1":
            _unregister_stale_ls_bundles(target, lsregister)
        subprocess.run([lsregister, "-f", str(target)], capture_output=True, check=False)


def _unregister_stale_ls_bundles(target: pathlib.Path, lsregister: str) -> None:
    try:
        keep = str(target.resolve())
        proc = subprocess.run(
            [lsregister, "-dump"],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=10,
            check=False,
        )
        if proc.returncode != 0:
            return
        stale: set[str] = set()
        for block in proc.stdout.split("--------------------------------------------------------------------------------"):
            if "app.pfer.spiti" not in block and "/Spiti.app" not in block and "/Spiti+.app" not in block:
                continue
            for line in block.splitlines():
                stripped = line.strip()
                if not stripped.startswith("path:"):
                    continue
                raw_path = stripped[len("path:"):].strip()
                if " (0x" in raw_path:
                    raw_path = raw_path.split(" (0x", 1)[0].strip()
                if not (raw_path.endswith("/Spiti.app") or raw_path.endswith("/Spiti+.app")):
                    continue
                if raw_path == keep or "/CoreSimulator/" in raw_path or "/Daemon Containers/" in raw_path:
                    continue
                stale.add(raw_path)
        for path in stale:
            subprocess.run([lsregister, "-u", path], capture_output=True, timeout=5, check=False)
    except Exception:
        pass


def promote_pending_to_applied_locked() -> None:
    pending = read_pending()
    incoming_paths = pending.get("changelogPaths") or []
    group = pending.get("group") or DEFAULT_GROUP
    if incoming_paths:
        existing = read_applied()
        existing_paths = existing.get("changelogPaths", []) if existing else []
        merged_paths = merge_unique_paths(existing_paths, incoming_paths)
        write_json_atomic(
            applied_json_path(),
            {
                "group": group,
                "changelogPaths": merged_paths,
                "sinceLastLaunchPath": SINCE_LAST_LAUNCH_PATH,
            },
        )
        update_since_last_launch_view(group, merged_paths)
    write_json_atomic(pending_json_path(), _empty_pending())


def apply_staged_update_locked(target: pathlib.Path) -> bool:
    staged = staged_app_path(target)
    if not staged.exists():
        return False
    atomic_swap_app(staged, target)
    promote_pending_to_applied_locked()
    return True


def launch_app(target: pathlib.Path, headless: bool = False) -> None:
    if os.environ.get("SPITI_MAC_RESTART_SKIP_OPEN") == "1":
        return
    if headless:
        env = os.environ.copy()
        env["SPITI_HEADLESS_LAUNCH"] = "1"
        subprocess.run(
            ["open", "-g", "-j", "-a", str(target), "--args", "--headless-launch"],
            env=env,
            check=False,
        )
    else:
        subprocess.run(["open", "-a", str(target)], check=False)


def mac_app_socket_path() -> pathlib.Path:
    override = os.environ.get("SPITI_APP_SOCKET")
    if override:
        return pathlib.Path(override).expanduser()
    if os.environ.get("SPITI_DEV_ISOLATION") == "1":
        return pathlib.Path.home() / ".spiti" / "dev" / "mac-app.sock"
    return pathlib.Path.home() / ".spiti" / "mac-app.sock"


def control_socket_path() -> pathlib.Path:
    override = os.environ.get("SPITI_PEER_SOCKET")
    if override:
        return pathlib.Path(override).expanduser()
    if os.environ.get("SPITI_DEV_ISOLATION") == "1":
        return pathlib.Path.home() / ".spiti" / "dev" / "spiti.sock"
    return pathlib.Path.home() / ".spiti" / "daemon" / "spiti.sock"


def is_socket_connectable(path: pathlib.Path) -> bool:
    if not path.exists():
        return False
    sock = pysocket.socket(pysocket.AF_UNIX, pysocket.SOCK_STREAM)
    sock.settimeout(0.2)
    try:
        sock.connect(str(path))
        return True
    except OSError:
        return False
    finally:
        sock.close()


def restart_marker_path() -> pathlib.Path:
    return state_dir() / "restarting.json"


def clear_restart_marker() -> None:
    try:
        restart_marker_path().unlink()
    except FileNotFoundError:
        pass


def post_darwin_notification() -> None:
    if os.path.exists("/usr/bin/notifyutil"):
        subprocess.run(["/usr/bin/notifyutil", "-p", DARWIN_NOTIFICATION_NAME], check=False)


def verify_codesign(app_bundle: pathlib.Path) -> None:
    if os.environ.get("SPITI_MAC_RESTART_SKIP_CODESIGN") == "1":
        return
    proc = subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(app_bundle)],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"codesign verification failed for {app_bundle}: {proc.stderr.strip()}")


def copy_bundle_atomic(src: pathlib.Path, dst: pathlib.Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.parent / f".{dst.name}.copy.{os.getpid()}"
    if tmp.exists():
        shutil.rmtree(tmp)
    if shutil.which("ditto"):
        subprocess.run(["ditto", str(src), str(tmp)], check=True)
    else:
        shutil.copytree(src, tmp, symlinks=True)
    verify_codesign(tmp)
    if dst.exists():
        rc = _libc.renamex_np(os.fsencode(str(tmp)), os.fsencode(str(dst)), RENAME_SWAP)
        if rc != 0:
            err = ctypes.get_errno()
            shutil.rmtree(tmp, ignore_errors=True)
            raise OSError(err, os.strerror(err), str(tmp), None, str(dst))
        shutil.rmtree(tmp, ignore_errors=True)
    else:
        os.rename(tmp, dst)


def health_check(port: int) -> bool:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=0.8) as resp:
            return resp.status == 200
    except Exception:
        return False


def install_launch_agent(script_source: pathlib.Path | None = None) -> pathlib.Path:
    src = (script_source or pathlib.Path(__file__)).resolve()
    installed_script = state_dir() / "relauncher.py"
    if src != installed_script:
        shutil.copy2(src, installed_script)
        os.chmod(installed_script, 0o755)

    plist_path = pathlib.Path.home() / "Library" / "LaunchAgents" / f"{LAUNCH_AGENT_LABEL}.plist"
    plist_path.parent.mkdir(parents=True, exist_ok=True)
    log_dir = state_dir()
    plist_data = {
        "Label": LAUNCH_AGENT_LABEL,
        "ProgramArguments": [sys.executable, str(installed_script), "serve"],
        "RunAtLoad": True,
        "KeepAlive": True,
        "LimitLoadToSessionType": "Aqua",
        "ProcessType": "Interactive",
        "ThrottleInterval": 2,
        "StandardOutPath": str(log_dir / "relauncher.out.log"),
        "StandardErrorPath": str(log_dir / "relauncher.err.log"),
        "EnvironmentVariables": {
            "HOME": str(pathlib.Path.home()),
            "PATH": f"{pathlib.Path.home() / '.local' / 'bin'}:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        },
    }
    with open(plist_path, "wb") as f:
        plistlib.dump(plist_data, f)

    uid = os.getuid()
    domain_target = f"gui/{uid}/{LAUNCH_AGENT_LABEL}"
    subprocess.run(["launchctl", "bootout", domain_target], capture_output=True, check=False)
    subprocess.run(["launchctl", "bootstrap", f"gui/{uid}", str(plist_path)], check=True)
    subprocess.run(["launchctl", "kickstart", "-k", domain_target], capture_output=True, check=False)
    return plist_path


def ensure_relauncher_running(port: int) -> None:
    if os.environ.get("SPITI_MAC_RESTART_NO_LAUNCHD") == "1":
        return
    src = pathlib.Path(__file__).resolve()
    installed = state_dir() / "relauncher.py"
    needs_upgrade = (
        src != installed
        and src.exists()
        and (not installed.exists() or src.read_bytes() != installed.read_bytes())
    )
    if health_check(port) and not needs_upgrade:
        return
    install_launch_agent()
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if health_check(port):
            return
        time.sleep(0.05)
    raise RuntimeError(f"relauncher failed to answer health check on 127.0.0.1:{port} within 5s")


class RelauncherCoordinator:
    def __init__(self, target: pathlib.Path):
        self.target = target
        self._restart_lock = threading.Lock()
        self._restarting = False

    def status_payload(self) -> dict[str, Any]:
        with deploy_lock():
            staged = staged_app_path(self.target).exists()
            pending = read_pending()
            if not staged:
                return {
                    "generation": 0,
                    "requestedAt": None,
                    "stagedBuild": None,
                    "group": DEFAULT_GROUP,
                    "changelogPaths": [],
                    "staged": False,
                }
            return {
                "generation": pending["generation"],
                "requestedAt": pending["requestedAt"],
                "stagedBuild": pending["stagedBuild"],
                "group": pending["group"],
                "changelogPaths": pending["changelogPaths"],
                "staged": True,
            }

    def consume_applied_changes(self, consume: bool) -> dict[str, Any]:
        with deploy_lock():
            payload = read_applied()
            if payload is None:
                return {
                    "group": DEFAULT_GROUP,
                    "changelogPaths": [],
                    "sinceLastLaunchPath": SINCE_LAST_LAUNCH_PATH,
                }
            if consume:
                try:
                    applied_json_path().unlink()
                except FileNotFoundError:
                    pass
            return payload

    def trigger_restart_now(self, headless: bool = False) -> bool:
        with self._restart_lock:
            if self._restarting:
                return True
            self._restarting = True
        thread = threading.Thread(
            target=self._run_restart_sequence,
            args=(headless,),
            daemon=True,
        )
        thread.start()
        return True

    def _run_restart_sequence(self, headless: bool = False) -> None:
        try:
            sock_path = mac_app_socket_path()
            ctrl_sock_path = control_socket_path()
            marker = {
                "relauncherPid": os.getpid(),
                "startedAtMs": int(time.time() * 1000),
                "headless": headless,
                "socketPath": str(sock_path),
                "controlSocketPath": str(ctrl_sock_path),
            }
            try:
                write_json_atomic(restart_marker_path(), marker)
            except Exception:
                pass

            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and is_app_running(self.target):
                time.sleep(0.1)

            if is_app_running(self.target):
                for pid in running_app_pids(self.target):
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                grace = time.monotonic() + 2.0
                while time.monotonic() < grace and is_app_running(self.target):
                    time.sleep(0.1)

            with deploy_lock():
                apply_staged_update_locked(self.target)

            launch_app(self.target, headless=headless)
            wait_deadline = time.monotonic() + 8.0
            while time.monotonic() < wait_deadline and not (
                is_socket_connectable(sock_path) and is_socket_connectable(ctrl_sock_path)
            ):
                time.sleep(0.05)
        finally:
            clear_restart_marker()
            with self._restart_lock:
                self._restarting = False

    def watch_normal_quit_loop(self) -> None:
        while True:
            time.sleep(2.0)
            with self._restart_lock:
                if self._restarting:
                    continue
            staged = staged_app_path(self.target)
            if not staged.exists():
                continue
            if is_app_running(self.target):
                continue
            with self._restart_lock:
                if self._restarting:
                    continue
                with deploy_lock():
                    if staged.exists() and not is_app_running(self.target):
                        try:
                            apply_staged_update_locked(self.target)
                        except Exception as exc:
                            print(f"[relauncher] normal-quit swap failed: {exc}", file=sys.stderr, flush=True)


def make_handler(coordinator: RelauncherCoordinator):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return

        def _send_json(self, code: int, payload: dict[str, Any]) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            if self.path == "/health":
                self._send_json(200, {"ok": True})
            elif self.path == "/status":
                self._send_json(200, coordinator.status_payload())
            elif self.path == "/applied-changes":
                self._send_json(200, coordinator.consume_applied_changes(consume=False))
            else:
                self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length", "0") or "0")
            if length > 0:
                _ = self.rfile.read(length)
            if self.path == "/restart-now" or self.path.startswith("/restart-now?"):
                headless = "headless=1" in self.path or "headless=true" in self.path
                coordinator.trigger_restart_now(headless=headless)
                self._send_json(200, {"ok": True})
            elif self.path == "/consume-applied-changes":
                self._send_json(200, coordinator.consume_applied_changes(consume=True))
            else:
                self._send_json(404, {"error": "not found"})

    return Handler


def cmd_serve(_args: argparse.Namespace) -> int:
    target = target_app_path()
    port = server_port()
    coordinator = RelauncherCoordinator(target)
    watcher = threading.Thread(target=coordinator.watch_normal_quit_loop, daemon=True)
    watcher.start()

    class ReusableThreadingHTTPServer(ThreadingHTTPServer):
        allow_reuse_address = True

    server = ReusableThreadingHTTPServer(("127.0.0.1", port), make_handler(coordinator))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


def cmd_stage(args: argparse.Namespace) -> int:
    src_app = pathlib.Path(args.app).expanduser().resolve()
    if not src_app.is_dir():
        print(f"error: app bundle not found: {src_app}", file=sys.stderr)
        return 2

    changelog_path = normalize_changelog_path(args.changelog)
    if not changelog_path:
        print("error: --changelog must be a non-empty logical note path (e.g. projects/spiti/changelog/2026-12/28-slug)", file=sys.stderr)
        return 2

    group = (args.group or DEFAULT_GROUP).strip() or DEFAULT_GROUP
    target = target_app_path()
    staged = staged_app_path(target)
    port = server_port()
    now_iso = datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")

    verify_codesign(src_app)
    archive_old_changelogs(group=group)

    with deploy_lock():
        copy_bundle_atomic(src_app, staged)
        pending = read_pending()
        paths = merge_unique_paths(pending["changelogPaths"], [changelog_path])
        generation = int(pending["generation"]) + 1
        write_json_atomic(
            pending_json_path(),
            {
                "generation": generation,
                "requestedAt": now_iso,
                "stagedBuild": args.build or now_iso,
                "group": group,
                "changelogPaths": paths,
            },
        )

        if not is_app_running(target):
            apply_staged_update_locked(target)
            ensure_relauncher_running(port)
            launch_app(target)
            print(
                json.dumps(
                    {
                        "status": "installed-and-launched",
                        "target": str(target),
                        "generation": generation,
                        "group": group,
                        "changelogPaths": paths,
                    }
                )
            )
            return 0

    ensure_relauncher_running(port)
    post_darwin_notification()
    print(
        json.dumps(
            {
                "status": "staged-pending-restart",
                "staged": str(staged),
                "target": str(target),
                "generation": generation,
                "group": group,
                "changelogPaths": paths,
            }
        )
    )
    return 0


def cmd_notify(args: argparse.Namespace) -> int:
    target = target_app_path()
    staged = staged_app_path(target)
    if not staged.exists():
        print(f"error: no staged bundle at {staged}; run 'stage' first", file=sys.stderr)
        return 2
    port = server_port()
    now_iso = datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")
    changelog_path = normalize_changelog_path(args.changelog or "")
    group = (args.group or DEFAULT_GROUP).strip() or DEFAULT_GROUP
    with deploy_lock():
        pending = read_pending()
        incoming = [changelog_path] if changelog_path else []
        paths = merge_unique_paths(pending["changelogPaths"], incoming)
        generation = int(pending["generation"]) + 1
        write_json_atomic(
            pending_json_path(),
            {
                "generation": generation,
                "requestedAt": now_iso,
                "stagedBuild": pending.get("stagedBuild") or now_iso,
                "group": group,
                "changelogPaths": paths,
            },
        )
    ensure_relauncher_running(port)
    post_darwin_notification()
    print(json.dumps({"status": "notified", "generation": generation, "group": group, "changelogPaths": paths}))
    return 0


def cmd_install_agent(_args: argparse.Namespace) -> int:
    plist = install_launch_agent()
    print(json.dumps({"status": "installed", "plist": str(plist), "port": server_port()}))
    return 0


def cmd_archive_old(args: argparse.Namespace) -> int:
    group = (args.group or DEFAULT_GROUP).strip() or DEFAULT_GROUP
    moved = archive_old_changelogs(group=group)
    print(json.dumps({"status": "ok", "group": group, "moved": [{"from": s, "to": d} for s, d in moved]}))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Spiti+ Mac Catalyst graceful deploy & restart helper")
    sub = parser.add_subparsers(dest="command", required=True)

    p_serve = sub.add_parser("serve", help="Run loopback HTTP server and quit watcher")
    p_serve.set_defaults(func=cmd_serve)

    p_stage = sub.add_parser("stage", help="Stage a built Spiti.app and request graceful restart")
    p_stage.add_argument("--app", required=True, help="Path to built Release Mac Catalyst Spiti.app")
    p_stage.add_argument(
        "--changelog",
        required=True,
        help="Logical path of the authored Spiti+ changelog note (e.g. projects/spiti/changelog/2026-12-28-slug)",
    )
    p_stage.add_argument("--group", default=DEFAULT_GROUP, help="Spiti+ group slug (default: personal)")
    p_stage.add_argument("--build", default=None, help="Optional build/commit identifier")
    p_stage.set_defaults(func=cmd_stage)

    p_notify = sub.add_parser("notify", help="Bump generation and re-notify running Spiti+ without re-copying the app bundle")
    p_notify.add_argument("--changelog", default="", help="Optional logical changelog path to append")
    p_notify.add_argument("--group", default=DEFAULT_GROUP, help="Spiti+ group slug (default: personal)")
    p_notify.set_defaults(func=cmd_notify)

    p_install = sub.add_parser("install-agent", help="Install or refresh the LaunchAgent")
    p_install.set_defaults(func=cmd_install_agent)

    p_archive = sub.add_parser("archive-old", help="Move changelog entries from before yesterday into YYYY-MM/")
    p_archive.add_argument("--group", default=DEFAULT_GROUP, help="Spiti+ group slug (default: personal)")
    p_archive.set_defaults(func=cmd_archive_old)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
