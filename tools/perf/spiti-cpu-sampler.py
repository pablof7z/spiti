#!/usr/bin/env python3
"""Lightweight CPU-triggered sampler for Spiti+ on macOS.

Polls the installed Spiti+.app process every few seconds with negligible overhead.
When sustained CPU usage exceeds the threshold (default: >=40% for 2 consecutive
polls / ~6s after a 15s launch warmup), runs `/usr/bin/sample <pid> 5 2` with a
cooldown and saves the symbolicated report + metadata under
`~/.spiti/diagnostics/cpu-samples/`.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import signal
import subprocess
import sys
import time
from typing import Optional

DEFAULT_OUTPUT_DIR = pathlib.Path.home() / ".spiti" / "diagnostics" / "cpu-samples"
IN_APP_HITCH_DIR = (
    pathlib.Path.home()
    / "Library"
    / "Containers"
    / "app.pfer.spiti"
    / "Data"
    / "Library"
    / "Logs"
    / "SpitiHitches"
)
APP_EXECUTABLE_SUFFIX = "Spiti+.app/Contents/MacOS/Spiti"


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

    print(f"\nIn-app main-thread hitches ({IN_APP_HITCH_DIR}):")
    hitches = sorted(IN_APP_HITCH_DIR.glob("hitch-*.json"), reverse=True)[:limit]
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

    print(
        f"[{dt.datetime.now(dt.timezone.utc).isoformat()}] spiti-cpu-sampler started "
        f"(poll={args.poll_interval}s threshold={args.cpu_threshold}% "
        f"sustained={args.sustained_polls} cooldown={args.cooldown}s "
        f"sample={args.sample_duration}s/{args.sample_interval_ms}ms "
        f"out={args.output_dir})",
        flush=True,
    )

    while not stop:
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
                capture_sample(
                    pid=pid,
                    trigger_cpu=cpu,
                    sustained_seconds=sustained_s,
                    output_dir=args.output_dir,
                    duration_s=args.sample_duration,
                    interval_ms=args.sample_interval_ms,
                    max_samples=args.max_samples,
                )

        if args.once:
            break
        time.sleep(args.poll_interval)

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="CPU-triggered sampler for Spiti+ on macOS.")
    parser.add_argument(
        "--output-dir",
        type=pathlib.Path,
        default=pathlib.Path(os.environ.get("SPITI_CPU_SAMPLER_OUT", str(DEFAULT_OUTPUT_DIR))),
    )
    parser.add_argument("--poll-interval", type=float, default=3.0)
    parser.add_argument("--cpu-threshold", type=float, default=40.0)
    parser.add_argument("--sustained-polls", type=int, default=2)
    parser.add_argument("--warmup-seconds", type=int, default=15)
    parser.add_argument("--cooldown", type=float, default=600.0)
    parser.add_argument("--sample-duration", type=int, default=5)
    parser.add_argument("--sample-interval-ms", type=int, default=2)
    parser.add_argument("--max-samples", type=int, default=30)
    parser.add_argument("--once", action="store_true", help="Run one poll cycle and exit.")
    parser.add_argument("--sample-now", action="store_true", help="Capture one sample immediately.")
    parser.add_argument("--list", action="store_true", help="List recent CPU samples and in-app hitches.")
    args = parser.parse_args()

    if args.list:
        return list_diagnostics(args.output_dir)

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
