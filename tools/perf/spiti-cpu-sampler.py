#!/usr/bin/env python3
"""Lightweight CPU-triggered sampler & hitch watcher for Spiti+ on macOS.

Polls the installed Spiti+.app process every few seconds with negligible overhead
and watches in-app hitch reports from MainThreadHitchWatchdog.

When sustained CPU usage exceeds the threshold (default: >=40% for 2 consecutive
polls / ~6s, or a single >=75% spike, after a 15s launch warmup), runs
`/usr/bin/sample <pid> 5 2` with a cooldown and saves the symbolicated report +
metadata under `~/.spiti/diagnostics/cpu-samples/`.

When a new CPU sample or in-app hitch report appears, notifies the permanent
Mosaico agent `spiti-perf` (configured with `perSessionKey: false` and `agy`
harness) so a running session receives the alert directly and an offline session
is woken without ever spawning a storm of sessions.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import shutil
import signal
import socket
import subprocess
import sys
import time
from typing import Optional

DEFAULT_DIAG_DIR = pathlib.Path.home() / ".spiti" / "diagnostics"
DEFAULT_OUTPUT_DIR = DEFAULT_DIAG_DIR / "cpu-samples"
DEFAULT_STATE_FILE = DEFAULT_DIAG_DIR / "notified-state.json"
DEFAULT_NSEC_FILE = pathlib.Path.home() / ".spiti" / "daemon" / "mosaico-dispatch.nsec"
DEFAULT_AGENT_SLUG = "spiti-perf"
DEFAULT_CHANNEL = "#household"
MOSAICO_HOME = pathlib.Path.home() / ".mosaico"
MOSAICO_PROTOCOL_VERSION = 72

UNSANDBOXED_HITCH_DIR = pathlib.Path.home() / "Library" / "Logs" / "SpitiHitches"
CONTAINER_HITCH_DIR = (
    pathlib.Path.home()
    / "Library"
    / "Containers"
    / "app.pfer.spiti"
    / "Data"
    / "Library"
    / "Logs"
    / "SpitiHitches"
)
IN_APP_HITCH_DIRS = (UNSANDBOXED_HITCH_DIR, CONTAINER_HITCH_DIR)
APP_EXECUTABLE_SUFFIX = "Spiti+.app/Contents/MacOS/Spiti"


def scan_hitch_files(
    dirs: tuple[pathlib.Path, ...] = IN_APP_HITCH_DIRS,
) -> list[pathlib.Path]:
    """Return deduplicated `hitch-*.json` files across all watched hitch directories."""
    by_name: dict[str, pathlib.Path] = {}
    for directory in dirs:
        if not directory.exists():
            continue
        for hitch_path in directory.glob("hitch-*.json"):
            by_name.setdefault(hitch_path.name, hitch_path)
    return [by_name[name] for name in sorted(by_name)]


def parse_etime_seconds(etime: str) -> int:
    """Parse `ps` etime (`[[dd-]hh:]mm:ss`) into seconds."""
    text = etime.strip()
    days = 0
    if "-" in text:
        day_part, text = text.split("-", 1)
        days = int(day_part)
    parts = [int(p) for p in text.split(":")]
    if len(parts) == 2:
        hours, mins, secs = 0, parts[0], parts[1]
    elif len(parts) == 3:
        hours, mins, secs = parts[0], parts[1], parts[2]
    else:
        return 0
    return days * 86400 + hours * 3600 + mins * 60 + secs


def find_spiti_process() -> Optional[tuple[int, int, float]]:
    """Return `(pid, uptime_seconds, cpu_percent)` for the running Spiti+.app, or None."""
    try:
        proc = subprocess.run(
            ["/bin/ps", "-axo", "pid=,etime=,%cpu=,comm="],
            capture_output=True,
            text=True,
            check=True,
            timeout=5,
        )
    except (subprocess.SubprocessError, OSError):
        return None

    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 3)
        if len(parts) < 4:
            continue
        pid_s, etime_s, cpu_s, comm = parts
        if not comm.endswith(APP_EXECUTABLE_SUFFIX):
            continue
        try:
            pid = int(pid_s)
            uptime_s = parse_etime_seconds(etime_s)
            cpu = float(cpu_s.replace(",", "."))
            return (pid, uptime_s, cpu)
        except ValueError:
            continue
    return None


def prune_old_samples(output_dir: pathlib.Path, max_samples: int) -> None:
    txt_files = sorted(output_dir.glob("sample-*.txt"), reverse=True)
    for stale in txt_files[max_samples:]:
        stale.unlink(missing_ok=True)
        meta = stale.with_suffix(".meta.json")
        meta.unlink(missing_ok=True)


def capture_sample(
    pid: int,
    trigger_cpu: float,
    sustained_seconds: float,
    output_dir: pathlib.Path,
    duration_s: int,
    interval_ms: int,
    max_samples: int,
) -> Optional[pathlib.Path]:
    output_dir.mkdir(parents=True, exist_ok=True)
    now = dt.datetime.now(dt.timezone.utc)
    stamp = now.strftime("%Y%m%d-%H%M%S")
    cpu_tag = int(round(trigger_cpu))
    stem = f"sample-{stamp}-pid{pid}-cpu{cpu_tag}"
    sample_path = output_dir / f"{stem}.txt"
    meta_path = output_dir / f"{stem}.meta.json"

    try:
        subprocess.run(
            [
                "/usr/bin/sample",
                str(pid),
                str(duration_s),
                str(interval_ms),
                "-file",
                str(sample_path),
            ],
            capture_output=True,
            text=True,
            check=True,
            timeout=duration_s + 30,
        )
    except (subprocess.SubprocessError, OSError) as exc:
        print(
            f"[{now.isoformat()}] sample failed for pid={pid}: {exc}",
            file=sys.stderr,
            flush=True,
        )
        return None

    meta = {
        "timestamp": now.isoformat(),
        "pid": pid,
        "triggerCpuPercent": round(trigger_cpu, 1),
        "sustainedSeconds": round(sustained_seconds, 1),
        "sampleDurationSeconds": duration_s,
        "sampleIntervalMs": interval_ms,
        "sampleFile": str(sample_path),
    }
    meta_path.write_text(json.dumps(meta, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    prune_old_samples(output_dir, max_samples)
    print(
        f"[{now.isoformat()}] captured pid={pid} cpu={trigger_cpu:.1f}% "
        f"sustained={sustained_seconds:.1f}s -> {sample_path}",
        flush=True,
    )
    return sample_path


def _resolve_mosaico_bin() -> str:
    found = shutil.which("mosaico")
    if found:
        return found
    candidate = pathlib.Path.home() / ".local" / "bin" / "mosaico"
    return str(candidate)


def _durable_agent_pubkey(slug: str) -> Optional[str]:
    agent_file = MOSAICO_HOME / "agents" / f"{slug}.json"
    if not agent_file.exists():
        return None
    try:
        data = json.loads(agent_file.read_text(encoding="utf-8"))
        if data.get("perSessionKey") is False and isinstance(data.get("public_key"), str):
            return data["public_key"]
    except (OSError, json.JSONDecodeError):
        return None
    return None


def _mosaico_daemon_rpc(method: str, params: dict) -> dict:
    sock_path = str(MOSAICO_HOME / "daemon.sock")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(30.0)
        sock.connect(sock_path)
        f = sock.makefile("rwb", buffering=0)
        hello = {"protocol": MOSAICO_PROTOCOL_VERSION, "client_version": "spiti-cpu-sampler"}
        f.write((json.dumps(hello) + "\n").encode("utf-8"))
        _welcome = f.readline()
        req = {"id": 1, "method": method, "params": params}
        f.write((json.dumps(req) + "\n").encode("utf-8"))
        raw = f.readline()
    if not raw:
        raise RuntimeError(f"empty RPC response for {method}")
    resp = json.loads(raw.decode("utf-8"))
    if "error" in resp:
        raise RuntimeError(f"RPC {method} error: {resp['error']}")
    return resp.get("ok") or {}


def notify_mosaico_agent(
    agent_slug: str,
    channel: str,
    nsec_file: pathlib.Path,
    message: str,
) -> bool:
    """Deliver a concise alert to the permanent Mosaico agent without spawning duplicates.

    Tries `mosaico session send` against the agent's permanent pubkey first (which
    injects directly into a running session or wakes an offline session via Mosaico's
    offline-mention handler). If no session exists yet for that durable agent, boots
    it once via daemon `invite` RPC and retries `session send`.
    """
    pubkey = _durable_agent_pubkey(agent_slug)
    if not pubkey:
        print(
            f"[notify] durable agent {agent_slug!r} not configured with perSessionKey:false",
            file=sys.stderr,
            flush=True,
        )
        return False
    if not nsec_file.exists():
        print(f"[notify] missing signer key file: {nsec_file}", file=sys.stderr, flush=True)
        return False

    nsec = nsec_file.read_text(encoding="utf-8").strip()
    mosaico_bin = _resolve_mosaico_bin()

    # Keep under Mosaico's 600-char authored chat limit.
    body = message.strip()
    if len(body) > 560:
        body = body[:557] + "..."

    def _try_session_send() -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [mosaico_bin, "session", "send", "--nsec", nsec, pubkey, "--message", "-"],
            input=body,
            capture_output=True,
            text=True,
            timeout=20,
        )

    res = _try_session_send()
    if res.returncode == 0:
        print(f"[notify] delivered alert to {agent_slug} ({pubkey[:8]}...)", flush=True)
        return True

    # First-time bootstrap: spawn the durable agent once via daemon `pty_spawn`
    # (uses its permanent `perSessionKey: false` identity, managed transport, and
    # opens directly on the alert prompt). Subsequent alerts route via `session send`.
    workspace = channel.lstrip("#").split("/", 1)[0] or "household"
    try:
        _mosaico_daemon_rpc(
            "pty_spawn",
            {
                "agent": agent_slug,
                "root": workspace,
                "managed": True,
                "prompt": body,
            },
        )
        print(f"[notify] bootstrapped durable agent {agent_slug} in {workspace}", flush=True)
        return True
    except Exception as exc:
        # If another trigger spawned it concurrently, retry `session send` once.
        res2 = _try_session_send()
        if res2.returncode == 0:
            print(f"[notify] delivered alert to {agent_slug} after concurrent bootstrap", flush=True)
            return True
        print(
            f"[notify] bootstrap pty_spawn for {agent_slug} failed: {exc}",
            file=sys.stderr,
            flush=True,
        )
        return False


def _load_seen_hitches(state_file: pathlib.Path) -> set[str]:
    if not state_file.exists():
        return set()
    try:
        data = json.loads(state_file.read_text(encoding="utf-8"))
        return set(data.get("seenHitches") or [])
    except (OSError, json.JSONDecodeError):
        return set()


def _save_seen_hitches(state_file: pathlib.Path, seen: set[str]) -> None:
    state_file.parent.mkdir(parents=True, exist_ok=True)
    # Keep bounded history of the newest 200 hitch filenames.
    trimmed = sorted(seen)[-200:]
    state_file.write_text(
        json.dumps({"seenHitches": trimmed}, indent=2) + "\n",
        encoding="utf-8",
    )


def _format_alert(
    cpu_sample: Optional[pathlib.Path],
    cpu_pct: Optional[float],
    new_hitches: list[pathlib.Path],
) -> str:
    parts: list[str] = ["Spiti+ perf alert:"]
    if cpu_sample is not None:
        parts.append(f"CPU spike ({cpu_pct:.0f}%): {cpu_sample}")
    if new_hitches:
        newest = new_hitches[-1]
        max_ms = 0
        top_frame = ""
        for p in new_hitches:
            try:
                data = json.loads(p.read_text(encoding="utf-8"))
                ms = int(data.get("durationMs") or 0)
                if ms >= max_ms:
                    max_ms = ms
                    frames = data.get("frames") or []
                    top_frame = frames[0].strip() if frames else ""
            except (OSError, json.JSONDecodeError, ValueError):
                continue
        parts.append(
            f"{len(new_hitches)} main-thread hitch(es), max {max_ms}ms "
            f"(latest: {newest.name}; top: {top_frame[:90]})"
        )
    parts.append(
        "Inspect with `python3 ~/.spiti/diagnostics/spiti-cpu-sampler.py --list`, "
        "triage root cause, check projects/spiti/work, and fix or report."
    )
    return " ".join(parts)


def list_diagnostics(output_dir: pathlib.Path, limit: int = 10) -> int:
    print(f"CPU samples ({output_dir}):")
    cpu_metas = sorted(output_dir.glob("sample-*.meta.json"), reverse=True)[:limit]
    if not cpu_metas:
        print("  (none)")
    else:
        for meta_path in cpu_metas:
            try:
                data = json.loads(meta_path.read_text(encoding="utf-8"))
                print(
                    f"  {data.get('timestamp')}  cpu={data.get('triggerCpuPercent')}%  "
                    f"pid={data.get('pid')}  {data.get('sampleFile')}"
                )
            except (OSError, json.JSONDecodeError):
                print(f"  {meta_path}")

    watched = ", ".join(str(d) for d in IN_APP_HITCH_DIRS)
    print(f"\nIn-app main-thread hitches ({watched}):")
    hitches = list(reversed(scan_hitch_files()))[:limit]
    if not hitches:
        print("  (none)")
    else:
        for hitch_path in hitches:
            try:
                data = json.loads(hitch_path.read_text(encoding="utf-8"))
                top_frame = (data.get("frames") or ["<no frames>"])[0]
                print(
                    f"  {data.get('timestamp')}  {data.get('durationMs')}ms  "
                    f"{top_frame}  ({hitch_path.name})"
                )
            except (OSError, json.JSONDecodeError):
                print(f"  {hitch_path}")
    return 0


def run_daemon(args: argparse.Namespace) -> int:
    stop = False

    def _handle_signal(_signum: int, _frame: object) -> None:
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    consecutive_high = 0
    last_pid: Optional[int] = None
    last_capture_monotonic = 0.0
    last_notify_monotonic = 0.0

    seen_hitches = _load_seen_hitches(args.state_file)
    if not seen_hitches:
        existing_hitches = scan_hitch_files()
        if existing_hitches:
            # Seed existing hitch files on first run so we only alert on newly captured hitches.
            seen_hitches = {p.name for p in existing_hitches}
            _save_seen_hitches(args.state_file, seen_hitches)

    pending_hitches: list[pathlib.Path] = []

    print(
        f"[{dt.datetime.now(dt.timezone.utc).isoformat()}] spiti-cpu-sampler started "
        f"(poll={args.poll_interval}s threshold={args.cpu_threshold}% spike={args.spike_threshold}% "
        f"sustained={args.sustained_polls} cooldown={args.cooldown}s "
        f"notify_agent={args.notify_agent or 'off'} notify_cooldown={args.notify_cooldown}s "
        f"out={args.output_dir})",
        flush=True,
    )

    while not stop:
        captured_sample: Optional[pathlib.Path] = None
        captured_cpu: Optional[float] = None

        proc = find_spiti_process()
        if proc is None:
            consecutive_high = 0
            last_pid = None
        else:
            pid, uptime_s, cpu = proc
            if pid != last_pid:
                consecutive_high = 0
                last_pid = pid

            if uptime_s < args.warmup_seconds:
                consecutive_high = 0
            elif cpu >= args.spike_threshold:
                consecutive_high = args.sustained_polls
            elif cpu >= args.cpu_threshold:
                consecutive_high += 1
            else:
                consecutive_high = 0

            now_mono = time.monotonic()
            cooldown_ok = (
                last_capture_monotonic == 0.0
                or (now_mono - last_capture_monotonic) >= args.cooldown
            )
            if consecutive_high >= args.sustained_polls and cooldown_ok:
                sustained_s = consecutive_high * args.poll_interval
                last_capture_monotonic = now_mono
                consecutive_high = 0
                captured_sample = capture_sample(
                    pid=pid,
                    trigger_cpu=cpu,
                    sustained_seconds=sustained_s,
                    output_dir=args.output_dir,
                    duration_s=args.sample_duration,
                    interval_ms=args.sample_interval_ms,
                    max_samples=args.max_samples,
                )
                captured_cpu = cpu

        # Watch for newly written in-app main-thread hitch reports across unsandboxed & container dirs.
        current_hitches = scan_hitch_files()
        if current_hitches:
            newly_seen = [p for p in current_hitches if p.name not in seen_hitches]
            if newly_seen:
                for p in newly_seen:
                    seen_hitches.add(p.name)
                _save_seen_hitches(args.state_file, seen_hitches)
                pending_hitches.extend(newly_seen)

        # Deliver coalesced alert to permanent Mosaico agent if enabled and cooldown allows.
        if args.notify_agent and (captured_sample is not None or pending_hitches):
            now_mono = time.monotonic()
            notify_ok = (
                last_notify_monotonic == 0.0
                or (now_mono - last_notify_monotonic) >= args.notify_cooldown
            )
            if notify_ok:
                msg = _format_alert(captured_sample, captured_cpu, pending_hitches)
                if notify_mosaico_agent(
                    agent_slug=args.notify_agent,
                    channel=args.notify_channel,
                    nsec_file=args.nsec_file,
                    message=msg,
                ):
                    last_notify_monotonic = now_mono
                    pending_hitches.clear()

        if args.once:
            break
        time.sleep(args.poll_interval)

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="CPU-triggered sampler and hitch watcher for Spiti+ on macOS."
    )
    parser.add_argument(
        "--output-dir",
        type=pathlib.Path,
        default=pathlib.Path(os.environ.get("SPITI_CPU_SAMPLER_OUT", str(DEFAULT_OUTPUT_DIR))),
    )
    parser.add_argument("--state-file", type=pathlib.Path, default=DEFAULT_STATE_FILE)
    parser.add_argument("--poll-interval", type=float, default=3.0)
    parser.add_argument("--cpu-threshold", type=float, default=40.0)
    parser.add_argument("--spike-threshold", type=float, default=75.0)
    parser.add_argument("--sustained-polls", type=int, default=2)
    parser.add_argument("--warmup-seconds", type=int, default=15)
    parser.add_argument("--cooldown", type=float, default=600.0)
    parser.add_argument("--sample-duration", type=int, default=5)
    parser.add_argument("--sample-interval-ms", type=int, default=2)
    parser.add_argument("--max-samples", type=int, default=30)
    parser.add_argument(
        "--notify-agent",
        default=os.environ.get("SPITI_PERF_NOTIFY_AGENT", DEFAULT_AGENT_SLUG),
        help="Permanent Mosaico agent slug to notify (empty string disables).",
    )
    parser.add_argument("--notify-channel", default=DEFAULT_CHANNEL)
    parser.add_argument("--notify-cooldown", type=float, default=300.0)
    parser.add_argument("--nsec-file", type=pathlib.Path, default=DEFAULT_NSEC_FILE)
    parser.add_argument("--once", action="store_true", help="Run one poll cycle and exit.")
    parser.add_argument("--sample-now", action="store_true", help="Capture one sample immediately.")
    parser.add_argument("--list", action="store_true", help="List recent CPU samples and in-app hitches.")
    parser.add_argument("--notify-now", metavar="MESSAGE", help="Send a test/manual alert to the permanent Mosaico agent.")
    args = parser.parse_args()

    if args.list:
        return list_diagnostics(args.output_dir)

    if args.notify_now:
        ok = notify_mosaico_agent(
            agent_slug=args.notify_agent,
            channel=args.notify_channel,
            nsec_file=args.nsec_file,
            message=args.notify_now,
        )
        return 0 if ok else 1

    if args.sample_now:
        proc = find_spiti_process()
        if proc is None:
            print("Spiti+.app is not currently running.", file=sys.stderr)
            return 1
        pid, _, cpu = proc
        result = capture_sample(
            pid=pid,
            trigger_cpu=cpu,
            sustained_seconds=0.0,
            output_dir=args.output_dir,
            duration_s=args.sample_duration,
            interval_ms=args.sample_interval_ms,
            max_samples=args.max_samples,
        )
        return 0 if result is not None else 1

    return run_daemon(args)


if __name__ == "__main__":
    sys.exit(main())
