#!/usr/bin/env python3
"""Mirror active Mosaico turn state (`state == "working"`) into Spiti+ group presence."""
import json
import os
import signal
import subprocess
import sys
import time

POLL_INTERVAL_SECS = float(os.environ.get("SPITI_PRESENCE_BRIDGE_POLL_SECS", "2.0"))
NOTE_MAP_REFRESH_SECS = float(os.environ.get("SPITI_PRESENCE_BRIDGE_MAP_SECS", "10.0"))
LEASE_TTL_SECS = int(os.environ.get("SPITI_PRESENCE_BRIDGE_TTL_SECS", "10"))
GROUP = os.environ.get("SPITI_GROUP", "personal")

_STOP = False


def _handle_stop(_signum, _frame):
    global _STOP
    _STOP = True


def fetch_working_sessions() -> dict[str, str]:
    """Return {handle: status_title} for every running Mosaico session currently in a turn."""
    result = subprocess.run(
        ["mosaico", "session", "list", "--all-workspaces", "--state", "working", "--limit", "100", "--json"],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    if result.returncode != 0:
        return {}
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError:
        return {}
    working: dict[str, str] = {}
    for session in payload.get("sessions") or []:
        if session.get("state") != "working":
            continue
        handle = (session.get("handle") or "").strip().lstrip("@")
        if not handle:
            continue
        title = (session.get("title") or "").strip()
        working[handle] = title
    return working


def fetch_agent_note_map(group: str) -> dict[str, list[str]]:
    """Return {handle: [logical_path, ...]} for non-archived notes bound via mosaico-agent."""
    query = {
        "viewAs": "notes",
        "where": {
            "all": [
                ["property:mosaico-agent", "exists"],
                ["property:archived", "empty"],
            ]
        },
    }
    result = subprocess.run(
        ["spiti", "search", "--view", "-", "--group", group],
        input=json.dumps(query),
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    if result.returncode != 0:
        return {}
    try:
        report = json.loads(result.stdout)
    except json.JSONDecodeError:
        return {}
    by_agent: dict[str, list[str]] = {}
    for path in report.get("matchingNotePaths") or []:
        read = subprocess.run(
            ["spiti", "read", path, "--json", "--group", group],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if read.returncode != 0:
            continue
        try:
            note = json.loads(read.stdout)
        except json.JSONDecodeError:
            continue
        props = note.get("properties") or {}
        raw = props.get("mosaico-agent") or note.get("mosaico-agent") or ""
        if not isinstance(raw, str):
            continue
        handle = raw.strip().lstrip("@")
        if handle:
            by_agent.setdefault(handle, []).append(path)
    return by_agent


def set_presence(group: str, path: str, handle: str, status: str) -> None:
    cmd = [
        "spiti", "presence", "set", path,
        "--group", group,
        "--system", "mosaico",
        "--id", handle,
        "--name", handle,
        "--working",
        "--ttl", str(LEASE_TTL_SECS),
    ]
    if status:
        cmd.extend(["--status", status[:80]])
    subprocess.run(cmd, capture_output=True, text=True, timeout=5, check=False)


def clear_presence(group: str, path: str, handle: str) -> None:
    subprocess.run(
        [
            "spiti", "presence", "clear", path,
            "--group", group,
            "--system", "mosaico",
            "--id", handle,
        ],
        capture_output=True,
        text=True,
        timeout=5,
        check=False,
    )


def main() -> None:
    signal.signal(signal.SIGTERM, _handle_stop)
    signal.signal(signal.SIGINT, _handle_stop)

    agent_notes: dict[str, list[str]] = {}
    last_map_refresh = 0.0
    active_leases: set[tuple[str, str]] = set()

    while not _STOP:
        now = time.monotonic()
        if now - last_map_refresh >= NOTE_MAP_REFRESH_SECS:
            refreshed = fetch_agent_note_map(GROUP)
            if refreshed or not agent_notes:
                agent_notes = refreshed
            last_map_refresh = now

        working = fetch_working_sessions()
        desired: set[tuple[str, str]] = set()
        for handle, title in working.items():
            for path in agent_notes.get(handle, ()):
                desired.add((path, handle))
                set_presence(GROUP, path, handle, title)

        for path, handle in sorted(active_leases - desired):
            clear_presence(GROUP, path, handle)
        active_leases = desired

        time.sleep(POLL_INTERVAL_SECS)

    for path, handle in sorted(active_leases):
        clear_presence(GROUP, path, handle)


if __name__ == "__main__":
    main()
