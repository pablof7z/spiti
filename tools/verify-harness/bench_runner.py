"""Typing and Omnibar macrobenchmark runner for the unified Spiti+ Mac harness."""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path

from mac_harness_core import (
    EVIDENCE_ROOT,
    FloatingHUD,
    HUDDismissed,
    REPO_ROOT,
    build_mac_catalyst_app,
    compile_driver,
    compile_hud,
    git_rev,
    probe_m1,
    run_driver_raw,
    stop_process,
    verify_mac_ready,
    wait_for_hud_countdown,
)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def create_isolated_snapshot(source_dir: Path) -> tuple[Path, dict]:
    """Create a disposable read-only SQLite snapshot of a Spiti storage directory in /tmp."""
    if not source_dir.is_dir():
        raise RuntimeError(f"--snapshot-dir does not exist or is not a directory: {source_dir}")
    snap_dir = Path(tempfile.mkdtemp(prefix="spiti-omnibar-snapshot.", dir="/tmp"))
    before_hashes: dict[str, str] = {}
    sqlite_count = 0

    for meta_name in ("active-workspace", "groups.json", "profile.json", "device-identity.json", "local-settings.json"):
        src = source_dir / meta_name
        if src.is_file():
            shutil.copy2(src, snap_dir / meta_name)

    def backup_sqlite(src_db: Path, dst_db: Path):
        nonlocal sqlite_count
        dst_db.parent.mkdir(parents=True, exist_ok=True)
        before_hashes[str(src_db)] = _sha256_file(src_db)
        res = subprocess.run(
            ["sqlite3", "-readonly", str(src_db), f".backup '{dst_db}'"],
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            raise RuntimeError(f"sqlite3 .backup failed for {src_db}: {res.stderr.strip()}")
        sqlite_count += 1

    try:
        root_db = source_dir / "workspace.sqlite"
        if root_db.is_file():
            backup_sqlite(root_db, snap_dir / "workspace.sqlite")

        ws_root = source_dir / "workspaces"
        if ws_root.is_dir():
            for child in sorted(ws_root.iterdir()):
                if not child.is_dir():
                    continue
                dst_ws = snap_dir / "workspaces" / child.name
                dst_ws.mkdir(parents=True, exist_ok=True)
                for sub in child.iterdir():
                    if sub.is_file() and sub.suffix == ".sqlite":
                        backup_sqlite(sub, dst_ws / sub.name)
                    elif sub.is_file() and sub.suffix in (".json", ".txt") and not sub.name.endswith(("-wal", "-shm")):
                        shutil.copy2(sub, dst_ws / sub.name)

        if sqlite_count == 0:
            raise RuntimeError(f"No workspace.sqlite files found under {source_dir}")
    except BaseException:
        shutil.rmtree(snap_dir, ignore_errors=True)
        raise

    return snap_dir, {"sqlite_count": sqlite_count, "before_hashes": before_hashes}


def verify_snapshot_source_unchanged(before_hashes: dict[str, str]) -> bool:
    for path_str, old_hash in before_hashes.items():
        p = Path(path_str)
        if not p.is_file() or _sha256_file(p) != old_hash:
            return False
    return True


def _pct(sorted_vals: list[float], p: float) -> float:
    if not sorted_vals:
        return 0.0
    idx = min(len(sorted_vals) - 1, max(0, int(round((len(sorted_vals) - 1) * p))))
    return round(sorted_vals[idx], 2)


def _summarize_series(vals: list[float]) -> dict:
    if not vals:
        return {"count": 0, "p50_ms": 0.0, "p95_ms": 0.0, "p99_ms": 0.0, "max_ms": 0.0, "jitter_sd_ms": 0.0}
    s = sorted(vals)
    sd = round(statistics.pstdev(s), 2) if len(s) > 1 else 0.0
    return {
        "count": len(s),
        "p50_ms": _pct(s, 0.50),
        "p95_ms": _pct(s, 0.95),
        "p99_ms": _pct(s, 0.99),
        "max_ms": round(s[-1], 2),
        "jitter_sd_ms": sd,
    }


def join_omnibar_events(driver_events: list[dict], app_events: list[dict]) -> dict:
    """Join open-loop driver events with in-app LauncherPerfProbe events on the shared CACurrentMediaTime clock."""
    matched_pairs: list[tuple[dict, dict]] = []
    app_idx = 0
    unmatched_driver = 0

    for drv in driver_events:
        posted_t = drv["posted_t"]
        exp_len = drv["expected_query_len"]
        exp_cmd = drv["is_command_mode"]
        found_idx = None
        for j in range(app_idx, min(len(app_events), app_idx + 6)):
            ev = app_events[j]
            if ev["handler_end_t"] < posted_t - 0.005:
                continue
            if ev["query_len"] == exp_len and ev["is_command_mode"] == exp_cmd:
                found_idx = j
                break
        if found_idx is not None:
            matched_pairs.append((drv, app_events[found_idx]))
            app_idx = found_idx + 1
        else:
            unmatched_driver += 1

    def collect(pairs: list[tuple[dict, dict]]) -> dict:
        inps, input_delays, procs, preps, ranks, pres_delays = [], [], [], [], [], []
        presented_count = 0
        for drv, ev in pairs:
            sched_t = drv["scheduled_t"]
            start_t = ev["handler_start_t"]
            end_t = ev["handler_end_t"]
            pres_t = ev.get("presented_t")
            input_delays.append(max(0.0, (start_t - sched_t) * 1000.0))
            procs.append(ev["total_ms"])
            preps.append(ev["prep_ms"])
            ranks.append(ev["rank_ms"])
            if pres_t is not None:
                presented_count += 1
                pres_delays.append(max(0.0, (pres_t - end_t) * 1000.0))
                inps.append(max(0.0, (pres_t - sched_t) * 1000.0))
        return {
            "events_matched": len(pairs),
            "events_presented": presented_count,
            "inp": _summarize_series(inps),
            "input_delay": _summarize_series(input_delays),
            "processing": _summarize_series(procs),
            "prep": _summarize_series(preps),
            "rank": _summarize_series(ranks),
            "presentation_delay": _summarize_series(pres_delays),
        }

    measured_pairs = [(d, e) for (d, e) in matched_pairs if d.get("measured")]
    phases = {}
    for phase_name in ("short_prefix", "refinement", "backspace_broaden", "command_mode"):
        phase_pairs = [(d, e) for (d, e) in measured_pairs if d.get("phase") == phase_name]
        phases[phase_name] = collect(phase_pairs)

    return {
        "driver_events_total": len(driver_events),
        "driver_events_measured": sum(1 for d in driver_events if d.get("measured")),
        "app_events_total": len(app_events),
        "unmatched_driver_events": unmatched_driver,
        "overall": collect(measured_pairs),
        "by_phase": phases,
    }


def analyze_sample(sample_path: Path) -> dict:
    if not sample_path.exists():
        return {}
    lines = sample_path.read_text(errors="replace").splitlines()
    mstart = next((i for i, l in enumerate(lines) if "Main Thread" in l), None)
    if mstart is None:
        return {}
    mend = next(
        (i for i in range(mstart + 1, len(lines)) if re.match(r"^\s+\d+\s+Thread_", lines[i])),
        len(lines),
    )
    m_tot = re.match(r"^\s*(\d+)", lines[mstart])
    total = int(m_tot.group(1)) if m_tot else 0

    nodes = []
    for i in range(mstart, mend):
        m = re.match(r"^([ +!:|]*)(\d+)\s+(.*)$", lines[i])
        if m:
            nodes.append((len(m.group(1)), int(m.group(2)), m.group(3), i + 1))

    def count_non_nested(pat: str) -> int:
        c = 0
        skip = None
        for indent, cnt, text, _ in nodes:
            if skip is not None:
                if indent > skip:
                    continue
                skip = None
            if pat in text:
                c += cnt
                skip = indent
        return c

    idle = count_non_nested("__CFRunLoopServiceMachPort")
    active = max(0, total - idle)
    pct = lambda v: round((v * 100.0 / active), 1) if active else 0.0

    folder_watcher_samples = 0
    sync_recompute_samples = 0
    for line in lines:
        if "FolderWatcher.scanFolder()" in line:
            m = re.search(r"(\d+)\s+FolderWatcher\.scanFolder\(\)", line)
            if m:
                folder_watcher_samples = max(folder_watcher_samples, int(m.group(1)))
        if "SyncHub9recompute" in line or "note_download_counts" in line:
            m = re.search(r"(\d+)\s+", line)
            if m:
                sync_recompute_samples = max(sync_recompute_samples, int(m.group(1)))

    return {
        "main_thread_total_samples": total,
        "main_thread_idle_samples": idle,
        "main_thread_active_samples": active,
        "main_thread_active_pct": round((active * 100.0 / total), 1) if total else 0.0,
        "writing_tools_samples": count_non_nested("_updateWritingToolsAffordance:"),
        "writing_tools_pct_active": pct(count_non_nested("_updateWritingToolsAffordance:")),
        "hover_dispatcher_samples": count_non_nested("HoverEventDispatcher.receiveEvents"),
        "hover_dispatcher_pct_active": pct(count_non_nested("HoverEventDispatcher.receiveEvents")),
        "viewgraph_render_samples": count_non_nested("ViewGraphRootValueUpdater.render"),
        "viewgraph_render_pct_active": pct(count_non_nested("ViewGraphRootValueUpdater.render")),
        "ag_propagate_dirty_samples": count_non_nested("AG::Graph::propagate_dirty"),
        "ag_propagate_dirty_pct_active": pct(count_non_nested("AG::Graph::propagate_dirty")),
        "launcher_ranker_samples": count_non_nested("LauncherRanker"),
        "launcher_ranker_pct_active": pct(count_non_nested("LauncherRanker")),
        "fuzzy_matcher_samples": count_non_nested("QuickOpenFuzzyMatcher"),
        "fuzzy_matcher_pct_active": pct(count_non_nested("QuickOpenFuzzyMatcher")),
        "folder_watcher_scan_samples": folder_watcher_samples,
        "sync_recompute_samples": sync_recompute_samples,
    }


def compare_reports(before_path: Path, after_path: Path) -> None:
    b = json.loads(before_path.read_text())
    a = json.loads(after_path.read_text())

    def g(d, *keys, default=None):
        cur = d
        for k in keys:
            if not isinstance(cur, dict) or k not in cur:
                return default
            cur = cur[k]
        return cur

    b_mode = g(b, "config", "mode")
    a_mode = g(a, "config", "mode")
    if b_mode not in ("editor", "omnibar") or a_mode not in ("editor", "omnibar"):
        print(f"[compare] ERROR: both inputs must be typing/omnibar benchmark reports (got {b_mode!r} vs {a_mode!r})", file=sys.stderr)
        sys.exit(2)
    if b_mode != a_mode:
        print(f"[compare] ERROR: mismatched modes ({b_mode} vs {a_mode})", file=sys.stderr)
        sys.exit(2)
    if b.get("integrity_ok") is False or a.get("integrity_ok") is False:
        print(
            f"[compare] WARNING: comparing report(s) with integrity_ok=False "
            f"(before={b.get('integrity_ok')}, after={a.get('integrity_ok')})",
            file=sys.stderr,
        )
    b_cadence = g(b, "config", "cadence_ms")
    a_cadence = g(a, "config", "cadence_ms")
    if b_cadence != a_cadence:
        print(f"[compare] WARNING: cadence differs ({b_cadence}ms vs {a_cadence}ms)", file=sys.stderr)
    b_corpus = g(b, "config", "corpus_type", default="synthetic")
    a_corpus = g(a, "config", "corpus_type", default="synthetic")
    if b_corpus != a_corpus:
        print(f"[compare] WARNING: corpus_type differs ({b_corpus} vs {a_corpus})", file=sys.stderr)

    if b_mode == "omnibar":
        rows = [
            ("INP P50 (ms)", g(b, "omnibar_joined", "overall", "inp", "p50_ms"), g(a, "omnibar_joined", "overall", "inp", "p50_ms")),
            ("INP P95 (ms)", g(b, "omnibar_joined", "overall", "inp", "p95_ms"), g(a, "omnibar_joined", "overall", "inp", "p95_ms")),
            ("INP P99 (ms)", g(b, "omnibar_joined", "overall", "inp", "p99_ms"), g(a, "omnibar_joined", "overall", "inp", "p99_ms")),
            ("INP Jitter SD (ms)", g(b, "omnibar_joined", "overall", "inp", "jitter_sd_ms"), g(a, "omnibar_joined", "overall", "inp", "jitter_sd_ms")),
            ("Input Delay P95 (ms)", g(b, "omnibar_joined", "overall", "input_delay", "p95_ms"), g(a, "omnibar_joined", "overall", "input_delay", "p95_ms")),
            ("Refresh Prep P95 (ms)", g(b, "omnibar_joined", "overall", "prep", "p95_ms"), g(a, "omnibar_joined", "overall", "prep", "p95_ms")),
            ("LauncherRanker P95 (ms)", g(b, "omnibar_joined", "overall", "rank", "p95_ms"), g(a, "omnibar_joined", "overall", "rank", "p95_ms")),
            ("Presentation Delay P95 (ms)", g(b, "omnibar_joined", "overall", "presentation_delay", "p95_ms"), g(a, "omnibar_joined", "overall", "presentation_delay", "p95_ms")),
            ("Phase short_prefix INP P95 (ms)", g(b, "omnibar_joined", "by_phase", "short_prefix", "inp", "p95_ms"), g(a, "omnibar_joined", "by_phase", "short_prefix", "inp", "p95_ms")),
            ("Phase refinement INP P95 (ms)", g(b, "omnibar_joined", "by_phase", "refinement", "inp", "p95_ms"), g(a, "omnibar_joined", "by_phase", "refinement", "inp", "p95_ms")),
            ("Phase backspace_broaden INP P95 (ms)", g(b, "omnibar_joined", "by_phase", "backspace_broaden", "inp", "p95_ms"), g(a, "omnibar_joined", "by_phase", "backspace_broaden", "inp", "p95_ms")),
            ("Phase command_mode INP P95 (ms)", g(b, "omnibar_joined", "by_phase", "command_mode", "inp", "p95_ms"), g(a, "omnibar_joined", "by_phase", "command_mode", "inp", "p95_ms")),
            ("Hitch Time Ratio (ms/s)", g(b, "app_metrics", "hitch_time_ratio_ms_per_s"), g(a, "app_metrics", "hitch_time_ratio_ms_per_s")),
            ("Coalesced Frames", g(b, "app_metrics", "coalesced_count"), g(a, "app_metrics", "coalesced_count")),
            ("Main Thread Active %", g(b, "sample_summary", "main_thread_active_pct"), g(a, "sample_summary", "main_thread_active_pct")),
            ("Peak App CPU %", g(b, "cpu", "peak_pct"), g(a, "cpu", "peak_pct")),
        ]
    else:
        rows = [
            ("INP P50 (ms)", g(b, "app_metrics", "inp_p50_ms"), g(a, "app_metrics", "inp_p50_ms")),
            ("INP P95 (ms)", g(b, "app_metrics", "inp_p95_ms"), g(a, "app_metrics", "inp_p95_ms")),
            ("INP P99 (ms)", g(b, "app_metrics", "inp_p99_ms"), g(a, "app_metrics", "inp_p99_ms")),
            ("Editor Processing P95 (ms)", g(b, "app_metrics", "processing_p95_ms"), g(a, "app_metrics", "processing_p95_ms")),
            ("Hitch Time Ratio (ms/s)", g(b, "app_metrics", "hitch_time_ratio_ms_per_s"), g(a, "app_metrics", "hitch_time_ratio_ms_per_s")),
            ("Hitches >16.67ms", g(b, "app_metrics", "hitch_count_16ms"), g(a, "app_metrics", "hitch_count_16ms")),
            ("Main Thread Active %", g(b, "sample_summary", "main_thread_active_pct"), g(a, "sample_summary", "main_thread_active_pct")),
            ("FolderWatcher Scan Samples", g(b, "sample_summary", "folder_watcher_scan_samples"), g(a, "sample_summary", "folder_watcher_scan_samples")),
            ("SyncHub Recompute Samples", g(b, "sample_summary", "sync_recompute_samples"), g(a, "sample_summary", "sync_recompute_samples")),
            ("Peak App CPU %", g(b, "cpu", "peak_pct"), g(a, "cpu", "peak_pct")),
            ("Chars Observed / Sent", f"{g(b, 'app_metrics', 'total_chars_observed')}/{g(b, 'driver', 'chars_sent')}", f"{g(a, 'app_metrics', 'total_chars_observed')}/{g(a, 'driver', 'chars_sent')}"),
        ]

    print(f"\n### Before ({b.get('git_rev')}, {g(b, 'config', 'build_config')}) vs After ({a.get('git_rev')}, {g(a, 'config', 'build_config')})\n")
    print("| Metric | Before | After | Delta |")
    print("| --- | ---: | ---: | ---: |")
    for label, bv, av in rows:
        delta = ""
        if isinstance(bv, (int, float)) and isinstance(av, (int, float)):
            diff = av - bv
            sign = "+" if diff > 0 else ""
            pct_str = f" ({sign}{(diff / bv * 100):.1f}%)" if bv != 0 else ""
            delta = f"{sign}{diff:.2f}{pct_str}"
        print(f"| {label} | {bv} | {av} | {delta} |")


def run_benchmark(args: argparse.Namespace, mode: str) -> int:
    if args.snapshot_dir is None and args.scenario is None:
        print(
            "[bench] ERROR: --scenario is required unless --snapshot-dir is provided "
            "(choices: typing-perf-linklist, typing-perf-large).",
            file=sys.stderr,
        )
        return 2

    if args.snapshot_dir is not None:
        if args.host == "m1":
            print("[bench] ERROR: --snapshot-dir cannot be dispatched to M1; real workspace data must stay local.", file=sys.stderr)
            return 2
        args.host = "local"

    build_config = args.config
    if build_config == "auto":
        build_config = "Release" if args.snapshot_dir is not None else "Debug-O"
    if args.snapshot_dir is None and build_config == "Release":
        print("[bench] ERROR: synthetic workspaces rely on DEBUG SpitiReviewFixtures; pass --snapshot-dir for true Release or --config Debug-O for synthetic.", file=sys.stderr)
        return 2

    m1_note = None
    if args.host in ("auto", "m1"):
        m1_ok, m1_reason = probe_m1()
        if m1_ok:
            print(f"[bench] M1-laptop.local is ready ({m1_reason}); dispatching to M1 via sira...", flush=True)
            subcmd = "omnibar" if mode == "omnibar" else "typing"
            opts: list[str] = []
            if build_config != "Debug-O":
                opts.append(f"config={build_config}")
            if args.notes != 200:
                opts.append(f"notes={args.notes}")
            if args.chars != 120:
                opts.append(f"chars={args.chars}")
            if args.warmup != 10:
                opts.append(f"warmup={args.warmup}")
            if args.cadence_ms != 65.0:
                opts.append(f"cadence_ms={args.cadence_ms}")
            if args.hover_stride != 5:
                opts.append(f"hover_stride={args.hover_stride}")
            if args.no_live_presence:
                opts.append("no_live_presence=1")
            remote_cmd = ["tools/bench-mac", subcmd, args.scenario, args.label]
            if opts:
                remote_cmd.append(",".join(opts))
            cmd = [
                "sira", "run", "--host", "m1",
                "--task", "Spiti Mac Benchmark",
                "--action", f"Run {subcmd} {args.scenario} on M1",
                "--",
                *remote_cmd,
            ]
            res = subprocess.run(cmd, cwd=REPO_ROOT)
            return res.returncode
        m1_note = m1_reason
        if args.host == "m1":
            print(f"[bench] ERROR: M1 requested explicitly but not ready: {m1_reason}", file=sys.stderr)
            return 2
        print(f"[bench] M1-laptop.local unavailable for GUI bench ({m1_reason}); falling back to local Mac with floating HUD.", flush=True)

    try:
        driver_bin = compile_driver()
        pre = verify_mac_ready(driver_bin, min_idle_s=0.0, enforce_idle=False)
        hud_bin = None if args.no_hud else compile_hud()
    except RuntimeError as error:
        print(f"[bench] ERROR: {error}", file=sys.stderr)
        return 2

    owned_derived_data: Path | None = None
    if args.app:
        app_path = args.app
    else:
        try:
            if args.derived_data is not None:
                app_path = build_mac_catalyst_app(
                    args.derived_data, build_config=build_config, editor_probe=(mode == "editor")
                )
            else:
                owned_derived_data = Path(tempfile.mkdtemp(prefix="spiti-typing-bench-app.", dir="/tmp"))
                app_path = build_mac_catalyst_app(
                    None, owned_derived_data / "Spiti.app",
                    build_config=build_config, editor_probe=(mode == "editor")
                )
        except BaseException:
            if owned_derived_data is not None:
                shutil.rmtree(owned_derived_data, ignore_errors=True)
            raise
    app_exec = app_path / "Contents/MacOS/Spiti"
    if not app_exec.exists():
        if owned_derived_data is not None:
            shutil.rmtree(owned_derived_data, ignore_errors=True)
        raise RuntimeError(f"App executable missing: {app_exec}")

    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    out_dir = args.out if args.out else (EVIDENCE_ROOT / f"{ts}-{mode}-{args.label}")
    out_dir.mkdir(parents=True, exist_ok=True)

    review_id = str(uuid.uuid4())
    metrics_path = out_dir / ("omnibar-metrics.json" if mode == "omnibar" else "typing-metrics.json")
    driver_events_path = out_dir / "driver-events.json"
    sample_path = out_dir / "sample.txt"
    est_run_secs = 22 if mode == "omnibar" else int((args.chars + args.warmup) * (args.cadence_ms / 1000.0)) + 8

    snapshot_dir: Path | None = None
    snapshot_meta: dict | None = None
    if args.snapshot_dir is not None:
        print(f"[bench] Taking consistent read-only SQLite snapshot from {args.snapshot_dir}...", flush=True)
        try:
            snapshot_dir, snapshot_meta = create_isolated_snapshot(args.snapshot_dir)
        except BaseException:
            if owned_derived_data is not None:
                shutil.rmtree(owned_derived_data, ignore_errors=True)
            raise

    hud_title = f"Spiti+ {'Omnibar' if mode == 'omnibar' else 'Typing'} Benchmark ({args.label})"
    hud = FloatingHUD(hud_bin) if hud_bin else None
    if hud is not None:
        try:
            wait_for_hud_countdown(driver_bin, hud, hud_title, args.countdown, est_run_secs)
        except HUDDismissed as dismissed:
            if snapshot_dir is not None:
                shutil.rmtree(snapshot_dir, ignore_errors=True)
            if owned_derived_data is not None:
                shutil.rmtree(owned_derived_data, ignore_errors=True)
            print(f"[bench] {dismissed} Exiting with code {dismissed.exit_code}.", flush=True)
            return dismissed.exit_code

    env = os.environ.copy()
    env["DYLD_FRAMEWORK_PATH"] = str(app_path.resolve() / "Contents" / "Frameworks")
    if snapshot_dir is not None:
        env["SPITI_BENCHMARK_ISOLATED"] = "1"
        env["SPITI_BENCHMARK_STORAGE_DIR"] = str(snapshot_dir)
        env["SPITI_BENCHMARK_SUITE_ID"] = review_id
        if mode == "editor":
            env.setdefault("SPITI_BENCHMARK_OPEN_PATH", "home.md")
    else:
        env["SPITI_UI_REVIEW_ID"] = review_id
        env["SPITI_UI_REVIEW_SCENARIO"] = args.scenario
        env["SPITI_PERF_SEED_NOTES"] = str(args.notes)
        if mode == "editor" and not args.no_live_presence:
            env["SPITI_PERF_LIVE_PRESENCE"] = "1"

    if mode == "omnibar":
        env["SPITI_OMNIBAR_PERF_METRICS_OUT"] = str(metrics_path)
    else:
        env["SPITI_PERF_METRICS_OUT"] = str(metrics_path)
        env["SPITI_PERF_WARMUP_CHARS"] = str(args.warmup)

    if hud:
        hud.send({
            "phase": "running",
            "title": hud_title,
            "detail": f"Launching isolated app ({'real snapshot' if snapshot_dir else f'{args.notes} notes'})…",
            "eta": est_run_secs,
            "progress": 0.1,
        })

    app_log = open(out_dir / "app.log", "w")
    app_proc = subprocess.Popen([str(app_exec)], env=env, stdout=app_log, stderr=subprocess.STDOUT)
    cpu_samples: list[float] = []
    stop_cpu_poll = threading.Event()

    def poll_cpu():
        while not stop_cpu_poll.is_set():
            r = subprocess.run(["ps", "-p", str(app_proc.pid), "-o", "%cpu="], capture_output=True, text=True)
            if r.returncode == 0 and r.stdout.strip():
                try:
                    cpu_samples.append(float(r.stdout.strip()))
                except ValueError:
                    pass
            time.sleep(0.5)  # timer-allow: CPU sample interval during benchmark burst

    try:
        ready_deadline = time.time() + 45.0
        last_activate = 0.0
        last_open_launcher = 0.0
        if mode == "omnibar":
            time.sleep(2.5)  # timer-allow: allow workspace boot before pressing Cmd+P
        while time.time() < ready_deadline:
            if app_proc.poll() is not None:
                raise RuntimeError(f"Spiti.app exited prematurely with code {app_proc.returncode}")
            if hud and hud.action:
                raise KeyboardInterrupt("Aborted by user via HUD")
            if mode == "omnibar":
                if time.time() - last_open_launcher >= 4.0:
                    run_driver_raw(driver_bin, ["--activate", str(app_proc.pid)])
                    time.sleep(0.2)  # timer-allow: activation settle before Cmd+P
                    run_driver_raw(driver_bin, ["--open-launcher", str(app_proc.pid)])
                    last_open_launcher = time.time()
            else:
                if time.time() - last_activate >= 1.0:
                    run_driver_raw(driver_bin, ["--activate", str(app_proc.pid)])
                    last_activate = time.time()
            if metrics_path.exists():
                try:
                    data = json.loads(metrics_path.read_text())
                    if data.get("ready"):
                        break
                except Exception:
                    pass
            time.sleep(0.25)  # timer-allow: readiness file poll
        else:
            raise RuntimeError(f"Timed out waiting for Spiti.app readiness ({metrics_path.name} ready=true)")

        time.sleep(0.5)  # timer-allow: initial render settle

        cpu_thread = threading.Thread(target=poll_cpu, daemon=True)
        cpu_thread.start()

        burst_secs = 20 if mode == "omnibar" else max(5, int((args.chars + args.warmup) * (args.cadence_ms / 1000.0)) + 1)
        sample_proc = subprocess.Popen(
            ["sample", str(app_proc.pid), str(burst_secs), "1", "-f", str(sample_path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        if hud:
            hud.send({
                "phase": "running",
                "title": hud_title,
                "detail": "Running omnibar 4-phase query bursts…" if mode == "omnibar" else f"Typing {args.chars} chars (+{args.warmup} warmup)…",
                "eta": burst_secs + 2,
                "progress": 0.35,
            })

        if mode == "omnibar":
            drv_cmd = [
                "--drive-omnibar",
                "--pid", str(app_proc.pid),
                "--cadence-ms", str(args.cadence_ms),
                "--events-out", str(driver_events_path),
            ]
        else:
            drv_cmd = [
                "--drive-typing",
                "--pid", str(app_proc.pid),
                "--chars", str(args.chars),
                "--warmup", str(args.warmup),
                "--cadence-ms", str(args.cadence_ms),
                "--hover-stride", str(args.hover_stride),
            ]
        drv_res = run_driver_raw(driver_bin, drv_cmd)
        try:
            driver_data = json.loads(drv_res.stdout.strip().splitlines()[-1])
        except Exception:
            driver_data = {"chars_sent": 0, "aborted_reason": f"driver_parse_error: {drv_res.stdout} {drv_res.stderr}"}

        if hud:
            hud.send({
                "phase": "running",
                "title": hud_title,
                "detail": "Flushing metrics & finishing sample…",
                "eta": 2,
                "progress": 0.9,
            })

        if mode == "omnibar":
            expected_total = driver_data.get("chars_sent", 0)
            drain_deadline = time.time() + 12.0
            last_applied = -1
            stable_ticks = 0
            while time.time() < drain_deadline:
                try:
                    os.kill(app_proc.pid, signal.SIGUSR1)
                except ProcessLookupError:
                    break
                time.sleep(0.5)  # timer-allow: omnibar metrics drain poll
                if metrics_path.exists():
                    try:
                        m = json.loads(metrics_path.read_text())
                        applied = m.get("queries_applied", 0)
                        presented = m.get("generations_presented", 0)
                        if applied >= expected_total and presented >= applied:
                            break
                        if applied == last_applied and presented >= applied:
                            stable_ticks += 1
                            if stable_ticks >= 3:
                                break
                        else:
                            last_applied = applied
                            stable_ticks = 0
                    except Exception:
                        pass
        else:
            time.sleep(0.6)  # timer-allow: trailing keystrokes drain before SIGUSR1 flush
            try:
                os.kill(app_proc.pid, signal.SIGUSR1)
            except ProcessLookupError:
                pass
            time.sleep(0.4)  # timer-allow: wait for SIGUSR1 metrics write

        sample_proc.wait(timeout=25)
        stop_cpu_poll.set()
        cpu_thread.join(timeout=2)

    except KeyboardInterrupt:
        print("[bench] Aborted by user.", flush=True)
        return 76
    finally:
        stop_cpu_poll.set()
        stop_process(app_proc)
        app_log.close()
        if hud:
            hud.close()
        isolated_dir = Path(tempfile.gettempdir()) / "SpitiUIReview" / review_id
        shutil.rmtree(isolated_dir, ignore_errors=True)
        if snapshot_dir is not None:
            shutil.rmtree(snapshot_dir, ignore_errors=True)
        if owned_derived_data is not None:
            shutil.rmtree(owned_derived_data, ignore_errors=True)

    app_metrics = json.loads(metrics_path.read_text()) if metrics_path.exists() else {}
    sample_summary = analyze_sample(sample_path)
    (out_dir / "sample-summary.json").write_text(json.dumps(sample_summary, indent=2))

    snapshot_source_unchanged = None
    if snapshot_meta is not None:
        snapshot_source_unchanged = verify_snapshot_source_unchanged(snapshot_meta["before_hashes"])

    omnibar_joined = None
    if mode == "omnibar":
        driver_events = json.loads(driver_events_path.read_text()) if driver_events_path.exists() else []
        app_events = app_metrics.get("events", [])
        omnibar_joined = join_omnibar_events(driver_events, app_events)
        chars_sent = omnibar_joined["driver_events_measured"]
        chars_observed = omnibar_joined["overall"]["events_presented"]
        corpus_loaded = app_metrics.get("corpus_entry_count", 0) > 0
        integrity_ok = (
            driver_data.get("aborted_reason") is None
            and chars_sent > 0
            and chars_observed >= int(chars_sent * 0.90)
            and corpus_loaded
            and (snapshot_source_unchanged is not False)
        )
    else:
        chars_sent = driver_data.get("chars_sent", 0)
        chars_observed = app_metrics.get("total_chars_observed", 0)
        integrity_ok = (driver_data.get("aborted_reason") is None) and (chars_observed >= chars_sent) and (chars_sent > 0)

    os_ver = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
    report = {
        "timestamp": ts,
        "label": args.label,
        "git_rev": git_rev(short=True),
        "host": os.uname().nodename,
        "os_version": os_ver,
        "m1_fallback_reason": m1_note,
        "preflight": pre,
        "provenance": {
            "prebuilt_app": args.app is not None,
            "app_path": str(app_path),
            "build_config": build_config,
            "snapshot_source_unchanged": snapshot_source_unchanged,
        },
        "config": {
            "mode": mode,
            "build_config": build_config,
            "corpus_type": "real-snapshot" if args.snapshot_dir is not None else "synthetic",
            "chars": args.chars,
            "warmup": args.warmup,
            "cadence_ms": args.cadence_ms,
            "hover_stride": args.hover_stride,
            "notes": args.notes if args.snapshot_dir is None else app_metrics.get("corpus_entry_count", 0),
        },
        "driver": driver_data,
        "app_metrics": {k: v for k, v in app_metrics.items() if k != "events"},
        "omnibar_joined": omnibar_joined,
        "sample_summary": sample_summary,
        "cpu": {
            "samples": cpu_samples,
            "mean_pct": round(sum(cpu_samples) / len(cpu_samples), 1) if cpu_samples else 0.0,
            "peak_pct": round(max(cpu_samples), 1) if cpu_samples else 0.0,
        },
        "integrity_ok": integrity_ok,
        "evidence_dir": str(out_dir),
    }
    (out_dir / "report.json").write_text(json.dumps(report, indent=2))

    if mode == "omnibar" and omnibar_joined is not None:
        ov = omnibar_joined["overall"]
        print("\n=== Spiti+ E2E Omnibar Macrobenchmark Report ===")
        print(f"Evidence:     {out_dir}")
        print(f"Git rev:      {report['git_rev']} ({args.label}, build={build_config}, corpus={report['config']['corpus_type']}, entries={app_metrics.get('corpus_entry_count')})")
        print(f"Display:      {app_metrics.get('display_refresh_hz')}Hz (budget={app_metrics.get('frame_budget_ms')}ms)  Host load 1m={pre.get('load_avg_1m')}")
        print(f"Integrity:    {'PASS' if integrity_ok else 'FAIL'} (presented={chars_observed}/{chars_sent}, coalesced={app_metrics.get('coalesced_count')}, source_unchanged={snapshot_source_unchanged}, abort={driver_data.get('aborted_reason')})")
        print(f"INP (ms):     P50={ov['inp']['p50_ms']}  P95={ov['inp']['p95_ms']}  P99={ov['inp']['p99_ms']}  max={ov['inp']['max_ms']}  jitter_sd={ov['inp']['jitter_sd_ms']}")
        print(f"Breakdown P95: input={ov['input_delay']['p95_ms']}ms  prep={ov['prep']['p95_ms']}ms  rank={ov['rank']['p95_ms']}ms  present={ov['presentation_delay']['p95_ms']}ms")
        for pname, pdata in omnibar_joined["by_phase"].items():
            print(f"  Phase {pname:18s}: n={pdata['inp']['count']:2d}  INP P50={pdata['inp']['p50_ms']:6.2f}ms  P95={pdata['inp']['p95_ms']:6.2f}ms  rank_P95={pdata['rank']['p95_ms']:6.2f}ms")
        print(f"Hitches:      ratio={app_metrics.get('hitch_time_ratio_ms_per_s')} ms/s  >budget={app_metrics.get('hitch_count_frame_budget')}  >16.7ms={app_metrics.get('hitch_count_16ms')}")
        print(f"Main Thread:  active={sample_summary.get('main_thread_active_pct')}%  LauncherRanker={sample_summary.get('launcher_ranker_pct_active')}%  FuzzyMatcher={sample_summary.get('fuzzy_matcher_pct_active')}%  AGDirty={sample_summary.get('ag_propagate_dirty_pct_active')}%")
        print(f"CPU %:        mean={report['cpu']['mean_pct']}%  peak={report['cpu']['peak_pct']}%")
    else:
        print("\n=== Spiti+ E2E Typing Macrobenchmark Report ===")
        print(f"Evidence:     {out_dir}")
        print(f"Git rev:      {report['git_rev']} ({args.label})")
        print(f"Host load 1m: {pre.get('load_avg_1m')}")
        print(f"Integrity:    {'PASS' if integrity_ok else 'FAIL'} (observed={chars_observed}, sent={chars_sent}, abort={driver_data.get('aborted_reason')})")
        print(f"INP (ms):     P50={app_metrics.get('inp_p50_ms')}  P95={app_metrics.get('inp_p95_ms')}  P99={app_metrics.get('inp_p99_ms')}  max={app_metrics.get('inp_max_ms')}")
        print(f"Proc (ms):    P50={app_metrics.get('processing_p50_ms')}  P95={app_metrics.get('processing_p95_ms')}")
        print(f"Hitches:      ratio={app_metrics.get('hitch_time_ratio_ms_per_s')} ms/s  >16.7ms={app_metrics.get('hitch_count_16ms')}  >8.3ms={app_metrics.get('hitch_count_8ms')}")
        print(f"Main Thread:  active={sample_summary.get('main_thread_active_pct')}%  WritingTools={sample_summary.get('writing_tools_pct_active')}%  Hover={sample_summary.get('hover_dispatcher_pct_active')}%  AGDirty={sample_summary.get('ag_propagate_dirty_pct_active')}%")
        print(f"Background:   FolderWatcher={sample_summary.get('folder_watcher_scan_samples')} samples  SyncRecompute={sample_summary.get('sync_recompute_samples')} samples")
        print(f"CPU %:        mean={report['cpu']['mean_pct']}%  peak={report['cpu']['peak_pct']}%")
    return 0 if integrity_ok else 1
