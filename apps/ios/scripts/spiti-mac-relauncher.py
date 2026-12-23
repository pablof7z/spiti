#!/usr/bin/env python3
"""Graceful Mac Catalyst deploy stager & loopback relauncher for Spiti+.

Bridges the macOS App Sandbox + TCC boundary cleanly:
- External state lives in ~/.spiti/mac-restart/ (never inside ~/Library/Containers/).
- Spiti+.app communicates with this helper over 127.0.0.1 loopback HTTP.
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
import uuid
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

DEFAULT_PORT = 47291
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


def applied_md_path() -> pathlib.Path:
    return state_dir() / "applied-changes.md"


def lock_file_path() -> pathlib.Path:
    return state_dir() / "deploy.lock"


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


def read_pending() -> dict[str, Any]:
    path = pending_json_path()
    if not path.exists():
        return {"generation": 0, "requestedAt": None, "stagedBuild": None, "changes": []}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            raise ValueError("pending.json root must be object")
        data.setdefault("generation", 0)
        data.setdefault("requestedAt", None)
        data.setdefault("stagedBuild", None)
        data.setdefault("changes", [])
        return data
    except Exception:
        return {"generation": 0, "requestedAt": None, "stagedBuild": None, "changes": []}


def write_json_atomic(path: pathlib.Path, payload: dict[str, Any]) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def write_text_atomic(path: pathlib.Path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


_CODE_SPAN_OR_FENCE_RE = re.compile(
    r"(?P<fence>(?:^|\n)(?:```|~~~)[^\n]*\n[\s\S]*?\n(?:```|~~~)(?=\n|$))"
    r"|(?P<inline>(?P<ticks>`+)[^`\n]*?(?P=ticks))"
)
_LITERAL_NEWLINE_RE = re.compile(r"(?<!\\)(?:\\r)?\\n")


def normalize_notes_markdown(text: str) -> str:
    """Convert shell-escaped literal \\n / \\r\\n sequences into real newlines
    outside Markdown fenced code blocks and inline code spans."""
    if not text:
        return ""
    if "\\n" not in text and "\\r\\n" not in text:
        return text.strip()

    parts: list[str] = []
    last_end = 0
    for match in _CODE_SPAN_OR_FENCE_RE.finditer(text):
        segment = text[last_end : match.start()]
        parts.append(_LITERAL_NEWLINE_RE.sub("\n", segment))
        parts.append(match.group(0))
        last_end = match.end()
    parts.append(_LITERAL_NEWLINE_RE.sub("\n", text[last_end:]))
    return "".join(parts).strip()


def render_changes_markdown(changes: list[dict[str, Any]], existing: str | None = None) -> str:
    if not changes:
        return existing or ""
    lines: list[str] = []
    if existing and existing.strip():
        lines.append(existing.rstrip())
        lines.append("")
        lines.append("---")
        lines.append("")
    else:
        lines.append("# What Changed in Spiti+")
        lines.append("")
    for entry in changes:
        title = str(entry.get("title") or "Update").strip()
        notes = normalize_notes_markdown(str(entry.get("notes") or ""))
        ts = str(entry.get("timestamp") or "").strip()
        heading = f"## {title}"
        lines.append(heading)
        if ts:
            lines.append(f"*{ts}*")
        lines.append("")
        if notes:
            lines.append(notes)
            lines.append("")
    return "\n".join(lines).rstrip() + "\n"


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
        # `staged` now points to the previous bundle; unregister and remove it cleanly.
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

    # Refresh LaunchServices metadata for the swapped bundle (best-effort) so
    # nehelper/Local Network Privacy maps app.pfer.spiti to the live bundle UUID.
    if has_lsregister:
        if os.environ.get("SPITI_MAC_RESTART_NO_LAUNCHD") != "1":
            _unregister_stale_ls_bundles(target, lsregister)
        subprocess.run([lsregister, "-f", str(target)], capture_output=True, check=False)


def _unregister_stale_ls_bundles(target: pathlib.Path, lsregister: str) -> None:
    """Unregister stale DerivedData / /tmp Spiti.app bundles so LaunchServices
    maps app.pfer.spiti unambiguously to the installed target bundle."""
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
                # Strip trailing "(0x...)" if present.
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
    changes = pending.get("changes") or []
    if changes:
        applied_path = applied_md_path()
        existing = applied_path.read_text(encoding="utf-8") if applied_path.exists() else None
        rendered = render_changes_markdown(changes, existing=existing)
        write_text_atomic(applied_path, rendered)
    write_json_atomic(
        pending_json_path(),
        {"generation": 0, "requestedAt": None, "stagedBuild": None, "changes": []},
    )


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
    # Use ditto on macOS to preserve signatures, symlinks, and extended attributes.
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
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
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
                return {"generation": 0, "requestedAt": None, "stagedBuild": None, "changes": [], "staged": False}
            normalized_changes = [
                {**entry, "notes": normalize_notes_markdown(str(entry.get("notes") or ""))}
                if isinstance(entry, dict)
                else entry
                for entry in pending.get("changes", [])
            ]
            return {
                "generation": pending.get("generation", 0),
                "requestedAt": pending.get("requestedAt"),
                "stagedBuild": pending.get("stagedBuild"),
                "changes": normalized_changes,
                "staged": True,
            }

    def consume_applied_changes(self, consume: bool) -> dict[str, Any]:
        with deploy_lock():
            path = applied_md_path()
            if not path.exists():
                return {"markdown": None}
            content = path.read_text(encoding="utf-8")
            if consume:
                try:
                    path.unlink()
                except FileNotFoundError:
                    pass
            return {"markdown": content if content.strip() else None}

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
            # Record relauncher PID and socket paths in the restart marker so concurrent CLI
            # invocations wait for the replacement sockets instead of double-launching.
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

            # Wait up to 5s for the app to flush and exit cleanly.
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and is_app_running(self.target):
                time.sleep(0.1)

            # Fallback gentle SIGTERM if the app hung during exit.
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
            # Wait for the replacement app's Unix sockets to become connectable before
            # clearing restarting.json so CLI callers never double-launch during startup.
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
        """If the user quits Spiti+ via Cmd+Q while an update is staged,
        swap the staged bundle in without auto-relaunching."""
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
            # Double-check under lock so we never race with stage or restart-now.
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

    notes = args.notes or ""
    if args.notes_file:
        notes = pathlib.Path(args.notes_file).expanduser().read_text(encoding="utf-8")
    notes = normalize_notes_markdown(notes)

    title = args.title.strip()
    if not title:
        print("error: --title must not be empty", file=sys.stderr)
        return 2

    target = target_app_path()
    staged = staged_app_path(target)
    port = server_port()
    now_iso = datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")

    verify_codesign(src_app)

    with deploy_lock():
        copy_bundle_atomic(src_app, staged)
        pending = read_pending()
        changes = list(pending.get("changes") or [])
        changes.append(
            {
                "id": str(uuid.uuid4()),
                "title": title,
                "notes": notes,
                "timestamp": now_iso,
            }
        )
        generation = int(pending.get("generation") or 0) + 1
        write_json_atomic(
            pending_json_path(),
            {
                "generation": generation,
                "requestedAt": now_iso,
                "stagedBuild": args.build or now_iso,
                "changes": changes,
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
                        "changesCount": len(changes),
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
                "changesCount": len(changes),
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
    title = args.title.strip()
    notes = normalize_notes_markdown(args.notes or "")
    with deploy_lock():
        pending = read_pending()
        changes = list(pending.get("changes") or [])
        if title:
            changes.append(
                {
                    "id": str(uuid.uuid4()),
                    "title": title,
                    "notes": notes,
                    "timestamp": now_iso,
                }
            )
        elif not changes:
            changes.append(
                {
                    "id": str(uuid.uuid4()),
                    "title": "Update ready",
                    "notes": notes,
                    "timestamp": now_iso,
                }
            )
        generation = int(pending.get("generation") or 0) + 1
        write_json_atomic(
            pending_json_path(),
            {
                "generation": generation,
                "requestedAt": now_iso,
                "stagedBuild": pending.get("stagedBuild") or now_iso,
                "changes": changes,
            },
        )
    ensure_relauncher_running(port)
    post_darwin_notification()
    print(json.dumps({"status": "notified", "generation": generation, "changesCount": len(changes)}))
    return 0


def cmd_install_agent(_args: argparse.Namespace) -> int:
    plist = install_launch_agent()
    print(json.dumps({"status": "installed", "plist": str(plist), "port": server_port()}))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Spiti+ Mac Catalyst graceful deploy & restart helper")
    sub = parser.add_subparsers(dest="command", required=True)

    p_serve = sub.add_parser("serve", help="Run loopback HTTP server and quit watcher")
    p_serve.set_defaults(func=cmd_serve)

    p_stage = sub.add_parser("stage", help="Stage a built Spiti.app and request graceful restart")
    p_stage.add_argument("--app", required=True, help="Path to built Release Mac Catalyst Spiti.app")
    p_stage.add_argument("--title", required=True, help="Short change summary shown in Spiti+")
    p_stage.add_argument("--notes", default="", help="Optional markdown details / what to test")
    p_stage.add_argument("--notes-file", default=None, help="Optional path to markdown notes file")
    p_stage.add_argument("--build", default=None, help="Optional build/commit identifier")
    p_stage.set_defaults(func=cmd_stage)

    p_notify = sub.add_parser("notify", help="Bump generation and re-notify running Spiti+ without re-copying the app bundle")
    p_notify.add_argument("--title", default="", help="Optional change summary to append")
    p_notify.add_argument("--notes", default="", help="Optional markdown details")
    p_notify.set_defaults(func=cmd_notify)

    p_install = sub.add_parser("install-agent", help="Install and start the user LaunchAgent")
    p_install.set_defaults(func=cmd_install_agent)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
