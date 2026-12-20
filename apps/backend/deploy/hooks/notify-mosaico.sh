#!/usr/bin/env python3
"""Forward human edits on Mosaico-bound Spiti+ notes to their assigned agent."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time


def is_truthy_flag(value: object) -> bool:
    return value is True or (isinstance(value, str) and value.strip().lower() == "true")


def lookup_ci(mapping: dict, key: str) -> object:
    target = key.lower()
    for k, v in mapping.items():
        if isinstance(k, str) and k.lower() == target:
            return v
    return None


def load_nsec() -> str:
    env_nsec = os.environ.get("MOSAICO_NSEC", "").strip()
    if env_nsec:
        return env_nsec
    cfg_path = os.path.expanduser("~/.mosaico/config.json")
    if os.path.exists(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        key = str(cfg.get("mosaicoPrivateKey", "")).strip()
        if key:
            return key
    sibling = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mosaico-dispatch.nsec")
    if os.path.exists(sibling):
        with open(sibling, "r", encoding="utf-8") as f:
            key = f.read().strip()
        if key:
            return key
    raise RuntimeError("No Mosaico key found in MOSAICO_NSEC, ~/.mosaico/config.json, or mosaico-dispatch.nsec")


TRANSIENT_RELAY_ERRORS = (
    "relay not connected",
    "relay acceptance was not confirmed",
    "connection reset",
    "broken pipe",
    "timed out",
    "deadline has elapsed",
)
RETRY_BACKOFF_SECS = (1.0, 2.0, 4.0)


def is_transient_relay_error(stderr: str) -> bool:
    lower = stderr.lower()
    return any(needle in lower for needle in TRANSIENT_RELAY_ERRORS)


def check_target_session_deliverable(target: str) -> str | None:
    """Return an actionable error if `target` is missing or offline+non-resumable.

    Returns None when the target is running, resumable, or when session lookup
    cannot be completed (falling through to `mosaico session send`).
    """
    try:
        res = subprocess.run(
            ["mosaico", "session", "find", target, "--json"],
            text=True,
            capture_output=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    try:
        data = json.loads(res.stdout)
    except ValueError:
        return None
    sessions = data.get("sessions") if isinstance(data, dict) else None
    if not isinstance(sessions, list):
        return None
    exact = next((s for s in sessions if isinstance(s, dict) and s.get("handle") == target), None)
    if exact is None:
        return (
            f"mosaico-reply: no local Mosaico session matching @{target}; "
            "clear or rebind mosaico-agent to a live session\n"
        )
    if not exact.get("running") and not exact.get("resumable"):
        state = exact.get("state") or "offline"
        return (
            f"mosaico-reply: target session @{target} is {state} and not resumable; "
            "clear mosaico-agent to re-dispatch or rebind to an active session\n"
        )
    return None


def send_session_message(nsec: str, target: str, message: str) -> subprocess.CompletedProcess:
    cmd = ["mosaico", "session", "send", "--nsec", nsec, target, "--message", "-"]
    res = subprocess.run(cmd, input=message, text=True, capture_output=True)
    for delay in RETRY_BACKOFF_SECS:
        if res.returncode == 0 or not is_transient_relay_error(res.stderr or ""):
            return res
        time.sleep(delay)
        res = subprocess.run(cmd, input=message, text=True, capture_output=True)
    return res


def main() -> int:
    payload = json.load(sys.stdin)
    fm = payload.get("frontmatter") or {}
    if not is_truthy_flag(lookup_ci(fm, "mosaico")):
        return 0
    if is_truthy_flag(lookup_ci(fm, "archived")):
        return 0
    raw_target = lookup_ci(fm, "mosaico-agent")
    target = raw_target.strip().lstrip("@") if isinstance(raw_target, str) else ""
    if not target:
        return 0

    group = payload.get("group") or payload.get("group_name") or "personal"
    path = payload.get("path") or ""
    payload_note_id = (payload.get("note_id") or "").strip()

    # Re-check current opt-in, binding, and note identity before sending so an
    # opt-out, rebind, or path move while queued is honored.
    if path:
        live = subprocess.run(
            ["spiti", "read", path, "--json", "--group", group],
            capture_output=True, text=True, timeout=10, check=False,
        )
        if live.returncode != 0:
            if "note not found" in (live.stderr or "").lower():
                return 0
        else:
            try:
                note = json.loads(live.stdout)
                current_note_id = (note.get("note_id") or "").strip()
                if payload_note_id and current_note_id and current_note_id != payload_note_id:
                    return 0
                props = note.get("properties") if isinstance(note.get("properties"), dict) else {}
                live_mosaico = lookup_ci(note, "mosaico") or lookup_ci(props, "mosaico")
                live_archived = lookup_ci(note, "archived") or lookup_ci(props, "archived")
                if not is_truthy_flag(live_mosaico) or is_truthy_flag(live_archived):
                    return 0
                live_target = lookup_ci(note, "mosaico-agent") or lookup_ci(props, "mosaico-agent")
                target = live_target.strip().lstrip("@") if isinstance(live_target, str) else ""
                if not target:
                    return 0
            except ValueError:
                pass
    author = payload.get("author_name") or "Someone"
    added = payload.get("added_lines", 0)
    removed = payload.get("removed_lines", 0)
    diff = (payload.get("diff") or "").strip()

    header = f"[Spiti+] {author} edited {group}:{path} (+{added}/-{removed})"
    read_hint = f"Read: spiti read {path} --group {group}"

    if diff:
        inline = f"{header}\n{diff}"
        if len(inline) <= 580:
            message = inline
        else:
            diff_dir = os.path.expanduser("~/.spiti/daemon/diffs")
            os.makedirs(diff_dir, mode=0o700, exist_ok=True)
            safe_slug = re.sub(r"[^a-zA-Z0-9._-]+", "_", path).strip("_")[:60] or "note"
            ts = int(time.time())
            fd, patch_path = tempfile.mkstemp(prefix=f"{ts}-{safe_slug}-", suffix=".patch", dir=diff_dir)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(diff + "\n")
            footer = f"\n...\nFull diff: {patch_path}\n{read_hint}"
            budget = max(0, 580 - len(header) - 1 - len(footer))
            snippet = diff[:budget].rstrip()
            message = f"{header}\n{snippet}{footer}" if snippet else f"{header}{footer}"
    else:
        message = f"{header}\n{read_hint}"

    preflight_error = check_target_session_deliverable(target)
    if preflight_error:
        sys.stderr.write(preflight_error)
        return 1

    nsec = load_nsec()
    res = send_session_message(nsec, target, message)
    if res.returncode != 0:
        sys.stderr.write(res.stderr or f"mosaico session send failed with exit {res.returncode}\n")
        return res.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
