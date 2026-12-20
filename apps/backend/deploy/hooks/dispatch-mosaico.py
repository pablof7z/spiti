#!/usr/bin/env python3
"""Dispatch a fresh Mosaico agent for a matching Spiti note."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

WORKSPACE_MAP = [
    ("projects/spiti", "household"),
    ("projects/mosaico", "mosaico"),
    ("projects/fava", "fava2"),
    ("projects/pod0", "pod0"),
    ("projects/tts29-29er", "tts29"),
    ("projects/digdig", "digdig"),
    ("projects/cut-tracker", "cut-tracker"),
    ("projects/tools/opensidian", "opensidian"),
    ("projects/kalymnos-guidebook", "kalymnos-app"),
    ("projects/echo123", "echo123"),
]


def resolve_workspace(path: str) -> str:
    lower = path.lstrip("/").lower()
    for prefix, ws in WORKSPACE_MAP:
        if lower == prefix or lower.startswith(prefix + "/"):
            return ws
    return "household"


def run_spiti(
    group: str, *args: str, env: dict | None = None, data: str | None = None
) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["spiti", *args, "--group", group],
        input=data, capture_output=True, text=True, timeout=15, check=True, env=env,
    )


def is_truthy_flag(value: object) -> bool:
    return value is True or (isinstance(value, str) and value.strip().lower() == "true")


def lookup_prop(note_or_fm: dict, key: str) -> object:
    target = key.lower()
    for k, v in note_or_fm.items():
        if isinstance(k, str) and k.lower() == target:
            return v
    props = note_or_fm.get("properties")
    if isinstance(props, dict):
        for k, v in props.items():
            if isinstance(k, str) and k.lower() == target:
                return v
    return None


def extract_mosaico_agent(note_or_fm: dict) -> str:
    raw = lookup_prop(note_or_fm, "mosaico-agent")
    return raw.strip() if isinstance(raw, str) else ""


def extract_mosaico_flag(note_or_fm: dict) -> object:
    return lookup_prop(note_or_fm, "mosaico")


def is_archived(note_or_fm: dict) -> bool:
    return is_truthy_flag(lookup_prop(note_or_fm, "archived"))


def dispatch(group: str, path: str) -> str:
    workspace = resolve_workspace(path)
    state_dir = Path(__file__).resolve().parent
    target = os.environ.get("SPITI_DISPATCH_TARGET", "agy")
    prompt = (
        "Pablo queued work for you in a Personal Spiti+ note. "
        f"Read it with `spiti read {shlex.quote(path)} --group {shlex.quote(group)}`. "
        "Carry out the request and record your result in that note using `spiti edit` or `spiti apply`."
    )
    command = [
        "mosaico", "dispatch", "--workspace", workspace, target,
        "--nsec-file", str(state_dir / "mosaico-dispatch.nsec"),
        "--json", "--message", "-",
    ]
    for attempt in range(5):
        result = subprocess.run(command, input=prompt, text=True, capture_output=True)
        if result.returncode == 0:
            handle = json.loads(result.stdout)["handle"].removeprefix("@")
            if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{1,63}", handle):
                raise ValueError("Mosaico returned an invalid session handle")
            return handle
        stderr_lower = result.stderr.lower()
        retryable_channel = "does not exist" in result.stderr and "publish: channel" in result.stderr
        retryable_relay = (
            "relay not connected" in stderr_lower
            or "connection reset" in stderr_lower
            or "broken pipe" in stderr_lower
        )
        if (not retryable_channel and not retryable_relay) or attempt == 4:
            raise RuntimeError(result.stderr.strip() or "Mosaico dispatch failed")
        time.sleep(2)
    raise RuntimeError("Mosaico dispatch failed")


def main() -> None:
    payload = json.load(sys.stdin)
    group = payload["group"]
    path = payload["path"]
    payload_note_id = (payload.get("note_id") or "").strip()
    fm = payload.get("frontmatter") or {}
    if is_archived(fm) or extract_mosaico_agent(fm) or not is_truthy_flag(extract_mosaico_flag(fm)):
        return
    state = Path(__file__).resolve().parent / "dispatch-claims"
    state.mkdir(mode=0o700, exist_ok=True)
    claim_key = f"{group}\n{payload_note_id or path}"
    identity = hashlib.sha256(claim_key.encode()).hexdigest()
    receipt = state / f"{identity}.receipt"
    with (state / f"{identity}.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        note = json.loads(run_spiti(group, "read", path, "--json").stdout)
        current_note_id = (note.get("note_id") or "").strip()
        if payload_note_id and current_note_id and current_note_id != payload_note_id:
            receipt.unlink(missing_ok=True)
            return
        flagged = is_truthy_flag(extract_mosaico_flag(note))
        if is_archived(note) or extract_mosaico_agent(note) or not flagged:
            receipt.unlink(missing_ok=True)
            return
        if receipt.exists():
            handle = receipt.read_text().strip()
        else:
            handle = dispatch(group, path)
            tmp_receipt = receipt.with_suffix(".tmp")
            tmp_receipt.write_text(handle)
            tmp_receipt.replace(receipt)
        run_spiti(
            group, "edit", path, "--prop", f"mosaico-agent={handle}",
            env={**os.environ, "SPITI_SESSION_ID": "mosaico-hook"},
        )
        # Emit an initial short-TTL presence lease immediately on dispatch; the
        # Mosaico presence bridge renews it while the session is in a working turn.
        subprocess.run(
            [
                "spiti", "presence", "set", path,
                "--group", group,
                "--system", "mosaico",
                "--id", handle,
                "--name", handle,
                "--working",
                "--status", "Starting...",
                "--ttl", "20",
            ],
            capture_output=True, text=True, timeout=5, check=False,
        )
        receipt.unlink()


if __name__ == "__main__":
    try:
        main()
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        sys.exit("Spiti note read or claim failed")
    except (RuntimeError, ValueError, KeyError) as error:
        sys.exit(str(error))
