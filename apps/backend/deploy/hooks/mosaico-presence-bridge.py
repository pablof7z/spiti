#!/usr/bin/env python3
"""Mirror active Mosaico turn state (`state == "working"`) into Spiti+ group presence."""
import json
import os
import signal
import subprocess
import sys
import time

POLL_INTERVAL_SECS = float(os.environ.get("SPITI_PRESENCE_BRIDGE_POLL_SECS", "2.0"))
NOTE_MAP_REFRESH_SECS = float(os.environ.get("SPITI_PRESENCE_BRIDGE_MAP_SECS", "60.0"))
NOTE_MAP_RETRY_SECS = float(os.environ.get("SPITI_PRESENCE_BRIDGE_MAP_RETRY_SECS", "5.0"))
LEASE_TTL_SECS = int(os.environ.get("SPITI_PRESENCE_BRIDGE_TTL_SECS", "10"))
GROUP = os.environ.get("SPITI_GROUP", "personal")

_STOP = False


def _handle_stop(_signum, _frame):
    global _STOP
    _STOP = True


def fetch_working_sessions() -> dict[str, str] | None:
    """Return working sessions, or None when Mosaico could not be queried."""
    try:
        result = subprocess.run(
            ["mosaico", "session", "list", "--all-workspaces", "--state", "working", "--limit", "100", "--json"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None
    if result.returncode != 0:
        return None
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError:
        return None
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


def fetch_agent_note_map(
    group: str,
    handles: set[str],
    cached: dict[str, list[str]] | None = None,
) -> tuple[dict[str, list[str]], bool]:
    """Return note paths and whether every working-handle query succeeded."""
    cached = cached or {}
    by_agent: dict[str, list[str]] = {}
    succeeded = True
    for handle in sorted(handles):
        query = {
            "viewAs": "notes",
            "where": {
                "all": [
                    ["property:mosaico-agent", "=", handle],
                    ["property:status", "=", "in-progress"],
                    ["property:archived", "empty"],
                ]
            },
        }
        try:
            result = subprocess.run(
                ["spiti", "search", "--view", "-", "--group", group],
                input=json.dumps(query),
                capture_output=True,
                text=True,
                timeout=15,
                check=False,
            )
        except subprocess.TimeoutExpired:
            result = None
        if result is None or result.returncode != 0:
            succeeded = False
            if handle in cached:
                by_agent[handle] = cached[handle]
            continue
        try:
            report = json.loads(result.stdout)
        except json.JSONDecodeError:
            succeeded = False
            if handle in cached:
                by_agent[handle] = cached[handle]
            continue
        paths = report.get("matchingNotePaths") or []
        if paths:
            by_agent[handle] = paths
    return by_agent, succeeded


def map_refresh_due(
    now: float,
    working_handles: set[str],
    mapped_handles: set[str],
    last_attempt: float,
    last_success: float,
    previous_failed: bool,
) -> bool:
    if working_handles != mapped_handles or previous_failed:
        return now - last_attempt >= NOTE_MAP_RETRY_SECS
    return bool(working_handles) and now - last_success >= NOTE_MAP_REFRESH_SECS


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

    working: dict[str, str] = {}
    agent_notes: dict[str, list[str]] = {}
    mapped_handles: set[str] = set()
    last_map_attempt = -NOTE_MAP_RETRY_SECS
    last_map_success = 0.0
    map_refresh_failed = False
    active_leases: set[tuple[str, str]] = set()

    while not _STOP:
        now = time.monotonic()
        polled_working = fetch_working_sessions()
        if polled_working is not None:
            working = polled_working
        working_handles = set(working)
        if map_refresh_due(
            now,
            working_handles,
            mapped_handles,
            last_map_attempt,
            last_map_success,
            map_refresh_failed,
        ):
            agent_notes, succeeded = fetch_agent_note_map(
                GROUP, working_handles, cached=agent_notes
            )
            mapped_handles = working_handles
            last_map_attempt = now
            map_refresh_failed = not succeeded
            if succeeded:
                last_map_success = now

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
