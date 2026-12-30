"""Pinned-sidebar and live-sync edit Mac GUI workflow runners."""

from __future__ import annotations

import argparse
import datetime
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

from mac_harness_core import (
    EVIDENCE_ROOT,
    FloatingHUD,
    HUDDismissed,
    build_mac_catalyst_app,
    compile_driver,
    compile_hud,
    git_rev,
    mono_ms,
    run_driver,
    screenshot,
    stop_process,
    utc_now,
    verify_mac_ready,
    wait_for_hud_countdown,
)


def resolve_nstempdir() -> Path:
    res = subprocess.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True, text=True)
    if res.returncode == 0 and res.stdout.strip():
        return Path(res.stdout.strip())
    return Path(tempfile.gettempdir())


def send_mac_app_command(sock_path: Path, payload: dict, timeout: float = 5.0) -> dict:
    wire_payload = payload if "op" in payload else {"op": "ui_command", **payload}
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        s.connect(str(sock_path))
        s.sendall((json.dumps(wire_payload) + "\n").encode("utf-8"))
        chunks = []
        while True:
            data = s.recv(4096)
            if not data:
                break
            chunks.append(data)
            if b"\n" in data:
                break
    raw = b"".join(chunks).decode("utf-8", errors="replace").strip()
    return json.loads(raw) if raw else {"ok": False, "error": "empty_response"}


def run_spiti(spiti_bin: str, args: list[str], env: dict[str, str], stdin_text: str | None = None, timeout: float = 30.0) -> subprocess.CompletedProcess:
    return subprocess.run(
        [spiti_bin] + args,
        env=env,
        input=stdin_text,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def wait_for_file_containing(path: Path, needle: str, timeout: float = 15.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if path.exists():
            try:
                if needle in path.read_text(encoding="utf-8", errors="replace"):
                    return True
            except Exception:
                pass
        time.sleep(0.15)  # timer-allow: wait for driver key log file event
    return False


def wait_for_sync_convergence(
    spiti_bin: str,
    daemon_sock: Path,
    group_slug: str,
    note_logical: str,
    app_note_file: Path,
    cli_env: dict[str, str],
    timeout: float = 10.0,
) -> tuple[str, str, bool]:
    deadline = time.time() + timeout
    last_cli = ""
    last_app = ""
    stable_ticks = 0
    while time.time() < deadline:
        r = run_spiti(spiti_bin, ["read", "--socket", str(daemon_sock), "-g", group_slug, note_logical], cli_env)
        if r.returncode != 0 or not app_note_file.is_file():
            stable_ticks = 0
        else:
            app_text = app_note_file.read_text(encoding="utf-8")
            if r.stdout == app_text == last_cli == last_app:
                stable_ticks += 1
                if stable_ticks >= 4:
                    return r.stdout, app_text, True
            else:
                stable_ticks = 0
            last_cli, last_app = r.stdout, app_text
        time.sleep(0.25)  # timer-allow: P2P convergence stability poll
    return last_cli, last_app, False


def run_cli_burst(
    spiti_bin: str,
    daemon_sock: Path,
    group_slug: str,
    note_logical: str,
    markers: list[str],
    interval_s: float,
    cli_env: dict[str, str],
    anchor: str = "[cli anchor]",
    on_marker_applied=None,
    before_edit=None,
) -> list[dict]:
    receipts: list[dict] = []
    r0 = run_spiti(spiti_bin, ["read", "--socket", str(daemon_sock), "-g", group_slug, note_logical], cli_env)
    receipts.append({
        "phase": "initial_read",
        "ts_utc": utc_now(),
        "mono_ms": mono_ms(),
        "exit": r0.returncode,
        "len": len(r0.stdout),
    })

    for idx, marker in enumerate(markers):
        if idx > 0:
            time.sleep(interval_s)  # timer-allow: paced CLI burst interval
        if before_edit:
            before_edit(idx + 1)
        t_start_utc = utc_now()
        t_start_mono = mono_ms()
        res = run_spiti(
            spiti_bin,
            [
                "edit",
                "--socket", str(daemon_sock),
                "-g", group_slug,
                note_logical,
                "--replace", anchor, f"{marker} {anchor}",
            ],
            cli_env,
        )
        t_end_utc = utc_now()
        t_end_mono = mono_ms()
        try:
            parsed_out = json.loads(res.stdout)
        except Exception:
            parsed_out = {"raw_stdout": res.stdout.strip(), "raw_stderr": res.stderr.strip()}

        result_entry = None
        if isinstance(parsed_out, dict) and isinstance(parsed_out.get("results"), list) and parsed_out["results"]:
            result_entry = parsed_out["results"][0]

        rec = {
            "phase": "edit",
            "index": idx + 1,
            "marker": marker,
            "start_utc": t_start_utc,
            "end_utc": t_end_utc,
            "start_mono_ms": t_start_mono,
            "end_mono_ms": t_end_mono,
            "exit": res.returncode,
            "status": result_entry.get("status") if isinstance(result_entry, dict) else None,
            "change_id": result_entry.get("change_id") if isinstance(result_entry, dict) else None,
            "message": result_entry.get("message") if isinstance(result_entry, dict) else None,
            "raw": parsed_out,
        }
        receipts.append(rec)
        print(
            f"  [cli] {marker} exit={rec['exit']} status={rec['status']} change_id={rec['change_id']}",
            flush=True,
        )
        if on_marker_applied:
            on_marker_applied(idx + 1, rec)
        readback = run_spiti(spiti_bin, ["read", "--socket", str(daemon_sock), "-g", group_slug, note_logical], cli_env)
        rec["readback"] = {"utc": utc_now(), "exit": readback.returncode, "text": readback.stdout}

    rf = run_spiti(spiti_bin, ["read", "--socket", str(daemon_sock), "-g", group_slug, note_logical], cli_env)
    receipts.append({
        "phase": "post_burst_read",
        "ts_utc": utc_now(),
        "mono_ms": mono_ms(),
        "exit": rf.returncode,
        "text": rf.stdout,
    })
    return receipts


def missing_receipted_insertions(receipts: list[dict]) -> list[dict]:
    acknowledged = []
    missing = []
    for receipt in receipts:
        if receipt.get("phase") != "edit":
            continue
        if receipt.get("status") == "applied":
            acknowledged.append(receipt["marker"])
        readback = receipt["readback"]
        if readback["exit"] != 0:
            missing.append({"after": receipt["marker"], "read_failed": True})
            continue
        absent = [marker for marker in acknowledged if marker not in readback["text"]]
        if absent:
            missing.append({"after": receipt["marker"], "absent": absent})
    return missing


def contains_only_markers(body: str, expected: list[str]) -> bool:
    for marker in expected:
        if body.count(marker) != 1:
            return False
        body = body.replace(marker, "", 1)
    return not body.strip()


def compute_overlaps(cli_receipts: list[dict], key_log_path: Path) -> dict:
    keys = []
    if key_log_path.exists():
        for line in key_log_path.read_text().splitlines():
            if not line.strip():
                continue
            try:
                keys.append(json.loads(line))
            except Exception:
                pass
    if not keys:
        return {"key_events": 0, "overlapping_cli_edits": 0, "details": []}

    def to_epoch_ms(iso: str) -> int:
        dt = datetime.datetime.fromisoformat(iso.replace("Z", "+00:00"))
        return int(round(dt.timestamp() * 1000.0))

    key_times = [to_epoch_ms(k["ts_utc"]) for k in keys if "ts_utc" in k]
    k_min, k_max = min(key_times), max(key_times)
    overlapping = []
    for rec in cli_receipts:
        if rec.get("phase") != "edit":
            continue
        cs = to_epoch_ms(rec["start_utc"])
        ce = to_epoch_ms(rec["end_utc"])
        nearby_keys = [kt for kt in key_times if (cs - 500) <= kt <= (ce + 500)]
        in_span = (k_min - 500) <= cs <= (k_max + 500)
        if nearby_keys or in_span:
            overlapping.append({
                "marker": rec["marker"],
                "cli_start_utc": rec["start_utc"],
                "cli_end_utc": rec["end_utc"],
                "nearby_keys_within_500ms": len(nearby_keys),
            })
    return {
        "key_events": len(keys),
        "typing_start_utc": keys[0].get("ts_utc"),
        "typing_end_utc": keys[-1].get("ts_utc"),
        "overlapping_cli_edits": len(overlapping),
        "details": overlapping,
    }


def open_note_in_mac_app(app_sock: Path, group_id: str, logical_path: str) -> dict:
    return send_mac_app_command(app_sock, {
        "command": "navigate",
        "params": {
            "group": group_id,
            "path": logical_path,
            "activate": True,
        },
    })


@dataclass(frozen=True)
class MacReview:
    driver_bin: Path
    app_exec: Path
    runtime_dir: Path
    review_id: str
    out_dir: Path
    min_idle_s: float = 120.0
    hud_bin: Path | None = None
    countdown_s: int = 5

    @property
    def app_path(self) -> Path:
        return self.app_exec.parents[2]

    def launch(self, environment: dict[str, str], app_log, hud_title: str = "Spiti+ Mac Verification", est_run_secs: int = 15) -> tuple[subprocess.Popen, FloatingHUD | None]:
        hud: FloatingHUD | None = None
        if self.hud_bin is not None:
            verify_mac_ready(self.driver_bin, min_idle_s=0.0, enforce_idle=False)
            hud = FloatingHUD(self.hud_bin)
            wait_for_hud_countdown(self.driver_bin, hud, hud_title, self.countdown_s, est_run_secs)
        else:
            verify_mac_ready(self.driver_bin, min_idle_s=self.min_idle_s, enforce_idle=True)
        environment["SPITI_UI_REVIEW_ID"] = self.review_id
        environment["DYLD_FRAMEWORK_PATH"] = str(self.app_path.resolve() / "Contents" / "Frameworks")
        print(f"[harness] Launching Mac Catalyst Spiti.app (review_id={self.review_id})", flush=True)
        return subprocess.Popen([str(self.app_exec)], env=environment, stdout=app_log, stderr=subprocess.STDOUT), hud


def prepare_workflow(args: argparse.Namespace, label_prefix: str) -> tuple[MacReview, Path | None]:
    if args.app and not args.app_revision:
        raise ValueError("--app requires --app-revision for the evidence report")
    driver_bin = compile_driver()
    hud_bin = None if args.no_hud else compile_hud()
    verify_mac_ready(driver_bin, min_idle_s=args.min_idle, enforce_idle=(hud_bin is None))

    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    out_dir = args.out if args.out else (EVIDENCE_ROOT / f"{ts}-{label_prefix}-{args.label}")
    out_dir.mkdir(parents=True, exist_ok=True)
    print(f"[harness] Evidence dir: {out_dir}", flush=True)

    runtime_dir = Path(tempfile.mkdtemp(prefix="spiti-workflow-run-", dir="/tmp"))
    app_path = args.app
    if app_path is None:
        owned_app_dir = runtime_dir / "built-app"
        owned_app_dir.mkdir(parents=True, exist_ok=True)
        app_path = build_mac_catalyst_app(None, owned_app_dir / "Spiti.app", build_config="Debug-O")
    app_exec = app_path / "Contents/MacOS/Spiti"
    if not app_exec.is_file():
        shutil.rmtree(runtime_dir, ignore_errors=True)
        raise RuntimeError(f"Spiti executable not found at {app_exec}")

    review = MacReview(
        driver_bin=driver_bin,
        app_exec=app_exec,
        runtime_dir=runtime_dir,
        review_id=str(uuid.uuid4()).upper(),
        out_dir=out_dir,
        min_idle_s=args.min_idle,
        hud_bin=hud_bin,
        countdown_s=args.countdown,
    )
    return review, runtime_dir


def run_pinned_sidebar_workflow(args: argparse.Namespace) -> int:
    try:
        review, runtime_dir = prepare_workflow(args, "pinned-sidebar")
    except (RuntimeError, ValueError) as error:
        print(f"[harness] ERROR: {error}", file=sys.stderr)
        return 2

    try:
        storage_dir = review.runtime_dir / "workspace"
        storage_dir.mkdir()
        environment = {key: value for key, value in os.environ.items() if not key.startswith("SPITI_")}
        environment.update(
            SPITI_BENCHMARK_ISOLATED="1",
            SPITI_BENCHMARK_STORAGE_DIR=str(storage_dir),
            SPITI_BENCHMARK_SUITE_ID=review.review_id,
            SPITI_UI_REVIEW_SCENARIO="pinned-hoist-showcase",
        )
        report = {
            "timestamp_utc": utc_now(),
            "git_rev": args.app_revision or git_rev(),
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
            "architecture": os.uname().machine,
            "review_id": review.review_id,
            "scenario": "pinned-sidebar",
            "overall_passed": False,
        }
        app_proc = None
        hud = None
        try:
            with (review.out_dir / "app.log").open("w") as app_log:
                app_proc, hud = review.launch(
                    environment,
                    app_log,
                    hud_title=f"Spiti+ Pinned Sidebar Review ({args.label})",
                    est_run_secs=15,
                )
                effective_min_idle = 0.0 if hud is not None else review.min_idle_s
                code, result = run_driver(
                    review.driver_bin,
                    ["--pinned-sidebar", "--pid", str(app_proc.pid), "--out", str(review.out_dir), "--min-idle", str(effective_min_idle)],
                )
            report["driver"] = result
            report["driver_exit_code"] = code
            report["overall_passed"] = code == 0 and isinstance(result, dict) and result.get("passed") is True
        except HUDDismissed as dismissed:
            print(f"[harness] {dismissed} Exiting with code {dismissed.exit_code}.", flush=True)
            return dismissed.exit_code
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
            report["failure"] = str(error)
        finally:
            if hud is not None:
                hud.close()
            stop_process(app_proc)
            (review.out_dir / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"[harness] Pinned sidebar passed={report['overall_passed']}; report: {review.out_dir / 'report.json'}", flush=True)
        return 0 if report["overall_passed"] else 1
    finally:
        if runtime_dir is not None and not args.keep_runtime:
            shutil.rmtree(runtime_dir, ignore_errors=True)


def run_sync_edit_workflow(args: argparse.Namespace) -> int:
    if not args.fixture_bin.is_file():
        print("[harness] ERROR: Build //tools/verify-harness:sync_edit_fixture or pass --fixture-bin", file=sys.stderr)
        return 2
    selected_scenarios = [s.strip() for s in args.scenarios.split(",") if s.strip()]
    if not selected_scenarios or set(selected_scenarios) - {"disjoint-paragraphs", "same-paragraph", "clear-during-burst"}:
        print("[harness] ERROR: Choose at least one known scenario", file=sys.stderr)
        return 2

    try:
        review, runtime_dir = prepare_workflow(args, "sync-edit")
    except (RuntimeError, ValueError) as error:
        print(f"[harness] ERROR: {error}", file=sys.stderr)
        return 2

    app_review_dir: Path | None = None
    daemon_proc = None
    app_proc = None
    hud = None
    daemon_log = open(review.out_dir / "daemon.log", "w")
    app_log = open(review.out_dir / "app.log", "w")

    try:
        app_review_dir = resolve_nstempdir() / "SpitiUIReview" / review.review_id
        app_review_dir.mkdir(parents=True)

        daemon_state = review.runtime_dir / "daemon-state"
        daemon_state.mkdir(parents=True, exist_ok=True)
        daemon_sock = review.runtime_dir / "daemon.sock"
        daemon_cfg = review.runtime_dir / "daemon-config.json"
        daemon_cfg.write_text(json.dumps({"hooks": []}), encoding="utf-8")

        enroll_state = review.runtime_dir / "app-enroll-state"
        enroll_state.mkdir(parents=True, exist_ok=True)
        enroll_cfg = review.runtime_dir / "app-enroll-config.json"
        enroll_cfg.write_text(json.dumps({"hooks": []}), encoding="utf-8")

        app_sock = review.runtime_dir / "spiti-app.sock"
        perf_out = review.out_dir / "editor-ready.json"

        base_cli_env = os.environ.copy()
        base_cli_env["SPITI_ALLOW_LOOPBACK"] = "1"
        base_cli_env["SPITI_STATE_DIR"] = str(daemon_state)
        base_cli_env["SPITI_PEER_SOCKET"] = str(daemon_sock)
        base_cli_env["SPITI_DAEMON_CONFIG"] = str(daemon_cfg)
        base_cli_env["SPITI_SESSION_ID"] = f"concurrent-harness-{review.review_id[:8]}"
        base_cli_env["SPITI_SESSION_TITLE"] = "Concurrent Harness CLI"
        for k in list(base_cli_env.keys()):
            if k.startswith("MOSAICO_") or k == "CODEX_THREAD_ID":
                base_cli_env.pop(k, None)

        fixture_bin = str(args.fixture_bin.resolve())
        created = subprocess.run([fixture_bin, "create", str(daemon_state)], capture_output=True, text=True, timeout=15.0)
        if created.returncode != 0:
            raise RuntimeError(f"Fixture group creation failed: {created.stderr}")
        group_id, invite_token = created.stdout.splitlines()
        uuid.UUID(group_id)

        print("[harness] Starting disposable spiti headless daemon...", flush=True)
        daemon_proc = subprocess.Popen(
            [args.spiti_bin, "headless", "--config", str(daemon_cfg), "--state-dir", str(daemon_state), "--socket", str(daemon_sock)],
            env=base_cli_env,
            stdout=daemon_log,
            stderr=subprocess.STDOUT,
        )
        deadline = time.time() + 15.0
        group_slug = None
        while time.time() < deadline:
            if daemon_proc.poll() is not None:
                raise RuntimeError(f"Disposable daemon exited prematurely ({daemon_proc.returncode})")
            if daemon_sock.exists():
                gl = run_spiti(args.spiti_bin, ["group", "list", "--json", "--socket", str(daemon_sock)], base_cli_env)
                if gl.returncode == 0 and gl.stdout.strip():
                    try:
                        gdata = json.loads(gl.stdout)
                        items = gdata if isinstance(gdata, list) else gdata.get("groups", [])
                        if items:
                            group_slug = items[0].get("slug") or items[0].get("id") or group_id
                            break
                    except Exception:
                        pass
            time.sleep(0.2)  # timer-allow: wait for disposable daemon socket
        if not group_slug:
            raise RuntimeError("Timed out waiting for disposable daemon socket")
        print(f"[harness] Disposable daemon ready (group_slug={group_slug})", flush=True)

        lsof_bin = "/usr/sbin/lsof" if Path("/usr/sbin/lsof").is_file() else (shutil.which("lsof") or "lsof")
        loopback_address = None
        deadline = time.monotonic() + 15.0
        while time.monotonic() < deadline:
            sockets = subprocess.run([lsof_bin, "-a", "-nP", "-iUDP", "-p", str(daemon_proc.pid), "-Fn"], capture_output=True, text=True, timeout=3.0)
            addresses = {line[1:] for line in sockets.stdout.splitlines() if line.startswith("n127.0.0.1:")}
            if len(addresses) == 1:
                loopback_address = addresses.pop()
                break
            time.sleep(0.25)  # timer-allow: wait for daemon loopback UDP socket
        if loopback_address is None:
            raise RuntimeError("The disposable daemon did not publish one IPv4 loopback socket")
        routed_invite = subprocess.run([fixture_bin, "route", loopback_address], input=invite_token + "\n", capture_output=True, text=True, timeout=5.0)
        if routed_invite.returncode != 0:
            raise RuntimeError(f"Failed to route fixture invite: {routed_invite.stderr}")
        invite_token = routed_invite.stdout.strip()

        print("[harness] Enrolling Mac Editor peer into disposable group...", flush=True)
        enroll_env = os.environ.copy()
        enroll_env["SPITI_ALLOW_LOOPBACK"] = "1"
        enroll_env["SPITI_STATE_DIR"] = str(enroll_state)
        enroll_env["SPITI_DAEMON_CONFIG"] = str(enroll_cfg)
        enroll_env["SPITI_PEER_SOCKET"] = str(review.runtime_dir / "unused-enroll.sock")
        r = run_spiti(args.spiti_bin, [
            "group", "join", "-",
            "--state-dir", str(enroll_state),
            "--config", str(enroll_cfg),
            "--socket", str(review.runtime_dir / "unused-enroll.sock"),
        ], enroll_env, stdin_text=invite_token + "\n", timeout=30.0)
        if r.returncode != 0:
            raise RuntimeError(f"group join failed: {r.stdout}\n{r.stderr}")
        enrolled_dir = enroll_state / "groups" / group_id
        if not (enrolled_dir / "workspace.sqlite").exists():
            cand = list((enroll_state / "groups").glob("*/workspace.sqlite"))
            if not cand:
                raise RuntimeError(f"Enrolled workspace.sqlite not found under {enroll_state}")
            enrolled_dir = cand[0].parent
        for fname in ("workspace.sqlite", "workspace.sqlite-wal", "workspace.sqlite-shm"):
            src = enrolled_dir / fname
            if src.exists():
                shutil.copy2(src, app_review_dir / fname)
        print(f"[harness] Copied enrolled workspace.sqlite to {app_review_dir}", flush=True)

        seed_notes = {
            "/disjoint-paragraphs": (
                "# Disjoint Paragraphs Test\n\n"
                "Paragraph one anchor [cli anchor] stays intact during concurrent editing.\n\n"
                "Paragraph two baseline: "
            ),
            "/same-paragraph": (
                "# Same Paragraph Test\n\n"
                "Start [cli anchor] middle filler text in same paragraph tail: \n\n"
                "Untouched second paragraph."
            ),
            "/clear-during-burst": (
                "# Clear During Burst Test\n\n"
                "PRE_CLEAR_ALPHA_SENTINEL [prior 01] [prior 02] [cli anchor] trailing paragraph one.\n\n"
                "PRE_CLEAR_BETA_SENTINEL second paragraph content."
            ),
        }
        for npath, content in seed_notes.items():
            r = run_spiti(args.spiti_bin, ["edit", "--socket", str(daemon_sock), "-g", group_slug, npath, "--content-file", "-"], base_cli_env, stdin_text=content)
            if r.returncode != 0:
                raise RuntimeError(f"Seed failed for {npath}: {r.stdout}\n{r.stderr}")
        print("[harness] Seeded test notes via CLI daemon.", flush=True)

        app_env = os.environ.copy()
        app_env["SPITI_PEER_REVIEW"] = "1"
        app_env["SPITI_PEER_SOCKET"] = str(app_sock)
        app_env.pop("SPITI_APP_SOCKET", None)
        app_env["SPITI_PERF_METRICS_OUT"] = str(perf_out)
        app_env["SPITI_ALLOW_LOOPBACK"] = "1"
        app_env.pop("SPITI_BENCHMARK_ISOLATED", None)
        app_env.pop("SPITI_BENCHMARK_STORAGE_DIR", None)
        app_env.pop("SPITI_UI_REVIEW_SCENARIO", None)

        app_proc, hud = review.launch(
            app_env,
            app_log,
            hud_title=f"Spiti+ Sync Edit Review ({args.label})",
            est_run_secs=45,
        )

        app_notes_dir = app_review_dir / "notes"
        ready_deadline = time.time() + 30.0
        app_sock_ready = False
        notes_synced = False
        while time.time() < ready_deadline:
            if app_proc.poll() is not None:
                raise RuntimeError(f"Spiti.app exited prematurely ({app_proc.returncode})")
            if app_sock.exists() and not app_sock_ready:
                try:
                    pong = send_mac_app_command(app_sock, {"command": "ping"}, timeout=2.0)
                    if pong.get("ok"):
                        app_sock_ready = True
                        print("[harness] Mac Catalyst command socket ready.", flush=True)
                except Exception:
                    pass
            notes_synced = all(
                (note_file := app_notes_dir / f"{logical.removeprefix('/')}.md").is_file()
                and note_file.read_text(encoding="utf-8").rstrip() == initial.rstrip()
                for logical, initial in seed_notes.items()
            )
            if app_sock_ready and notes_synced:
                break
            time.sleep(0.25)  # timer-allow: wait for app socket and initial P2P sync

        if not app_sock_ready:
            raise RuntimeError("Timed out waiting for Mac Catalyst SPITI_APP_SOCKET")
        if not notes_synced:
            raise RuntimeError(f"Timed out waiting for P2P sync to project seeded notes into {app_notes_dir}")
        print("[harness] Paired P2P sync confirmed live between CLI daemon and Mac Catalyst app!", flush=True)

        run_driver(review.driver_bin, ["--activate", str(app_proc.pid)])
        time.sleep(0.6)  # timer-allow: initial layout settle

        markers_10 = [f"[burst {i:02d}]" for i in range(1, 11)]
        report: dict = {
            "timestamp_utc": utc_now(),
            "git_rev": args.app_revision or git_rev(),
            "group_id": group_id,
            "review_id": review.review_id,
            "scenarios": {},
            "overall_passed": True,
        }

        if "disjoint-paragraphs" in selected_scenarios:
            print("\n[harness] === Scenario 1: disjoint-paragraphs ===", flush=True)
            sdir = review.out_dir / "disjoint-paragraphs"
            sdir.mkdir(parents=True, exist_ok=True)
            nav = open_note_in_mac_app(app_sock, group_id, "/disjoint-paragraphs")
            print(f"  [nav] {nav}", flush=True)
            time.sleep(0.8)  # timer-allow: navigation settle
            _, focus_state = run_driver(review.driver_bin, ["--focus-editor", "--pid", str(app_proc.pid), "--caret", "end"])
            print(f"  [focus] {json.dumps(focus_state)}", flush=True)
            time.sleep(0.3)  # timer-allow: focus settle
            screenshot(review.driver_bin, app_proc.pid, sdir / "before.png")

            local_tokens = [f"dp{i:02d}" for i in range(1, 36)]
            typing_payload = " ".join(local_tokens) + " END_DISJOINT"
            key_log = sdir / "keys.jsonl"
            type_holder: dict = {}

            def do_typing():
                c, res = run_driver(review.driver_bin, [
                    "--type-stream", "--pid", str(app_proc.pid),
                    "--text", typing_payload, "--cadence-ms", "115", "--log", str(key_log),
                ], timeout=90.0)
                type_holder["exit"] = c
                type_holder["result"] = res

            t_thread = threading.Thread(target=do_typing)
            t_thread.start()
            time.sleep(0.4)  # timer-allow: let typing start before CLI burst

            during_taken = {"done": False}
            def on_applied(idx, rec):
                if idx == 5 and not during_taken["done"]:
                    during_taken["done"] = True
                    screenshot(review.driver_bin, app_proc.pid, sdir / "during.png")

            cli_receipts = run_cli_burst(
                args.spiti_bin, daemon_sock, group_slug, "/disjoint-paragraphs",
                markers_10, args.burst_interval, base_cli_env, on_marker_applied=on_applied,
            )
            t_thread.join(timeout=60.0)
            time.sleep(1.0)  # timer-allow: post-burst settle

            app_file = app_notes_dir / "disjoint-paragraphs.md"
            final_cli, final_app, converged = wait_for_sync_convergence(
                args.spiti_bin, daemon_sock, group_slug, "/disjoint-paragraphs", app_file, base_cli_env, timeout=10.0
            )
            _, final_ax = run_driver(review.driver_bin, ["--ax-state", str(app_proc.pid)])
            screenshot(review.driver_bin, app_proc.pid, sdir / "after.png")

            applied_markers = [r["marker"] for r in cli_receipts if r.get("phase") == "edit" and r.get("status") == "applied"]
            missing_cli = [m for m in applied_markers if m not in final_cli]
            missing_app = [m for m in applied_markers if m not in final_app]
            missing_tokens_cli = [tok for tok in local_tokens if tok not in final_cli]
            missing_tokens_app = [tok for tok in local_tokens if tok not in final_app]
            alerts = final_ax.get("alert_texts", []) if isinstance(final_ax, dict) else []
            overlaps = compute_overlaps(cli_receipts, key_log)
            transient_loss = missing_receipted_insertions(cli_receipts)

            final_ax_val = final_ax.get("value", "") if isinstance(final_ax, dict) else ""
            final_sel_loc = final_ax.get("selected_location", -1) if isinstance(final_ax, dict) else -1
            p2_idx = final_ax_val.find("Paragraph two baseline:")
            caret_in_p2 = p2_idx >= 0 and final_sel_loc >= p2_idx and final_ax.get("focused", False)
            typing_complete = (
                type_holder.get("exit") == 0
                and isinstance(type_holder.get("result"), dict)
                and type_holder["result"].get("chars_sent") == len(typing_payload)
            )
            exact_tail = all(typing_payload.strip() in text for text in (final_cli, final_app, final_ax_val))

            passed = (
                len(applied_markers) == 10 and not transient_loss and not missing_cli and not missing_app
                and not missing_tokens_cli and not missing_tokens_app and converged and not alerts
                and caret_in_p2 and typing_complete and exact_tail and overlaps["overlapping_cli_edits"] > 0
            )
            if not passed:
                report["overall_passed"] = False

            (sdir / "cli-receipts.json").write_text(json.dumps(cli_receipts, indent=2), encoding="utf-8")
            (sdir / "final-cli.md").write_text(final_cli, encoding="utf-8")
            (sdir / "final-app.md").write_text(final_app, encoding="utf-8")
            report["scenarios"]["disjoint-paragraphs"] = {
                "passed": passed, "applied_markers_count": len(applied_markers),
                "transient_loss": transient_loss, "missing_markers_cli": missing_cli,
                "missing_markers_app": missing_app, "missing_local_tokens_cli": missing_tokens_cli,
                "missing_local_tokens_app": missing_tokens_app, "converged": converged,
                "caret_in_p2": caret_in_p2, "final_selected_location": final_sel_loc,
                "alerts": alerts, "typing": type_holder, "overlaps": overlaps,
                "final_cli_text": final_cli, "final_app_text": final_app, "final_ax_value": final_ax_val,
            }

        if "same-paragraph" in selected_scenarios:
            print("\n[harness] === Scenario 2: same-paragraph ===", flush=True)
            sdir = review.out_dir / "same-paragraph"
            sdir.mkdir(parents=True, exist_ok=True)
            nav = open_note_in_mac_app(app_sock, group_id, "/same-paragraph")
            print(f"  [nav] {nav}", flush=True)
            time.sleep(0.8)  # timer-allow: navigation settle
            _, focus_state = run_driver(review.driver_bin, ["--focus-editor", "--pid", str(app_proc.pid), "--caret", "line1-end"])
            print(f"  [focus] {json.dumps(focus_state)}", flush=True)
            time.sleep(0.3)  # timer-allow: focus settle
            screenshot(review.driver_bin, app_proc.pid, sdir / "before.png")

            local_tokens = [f"sp{i:02d}" for i in range(1, 31)]
            typing_payload = " " + " ".join(local_tokens) + " END_SAMEP"
            key_log = sdir / "keys.jsonl"
            type_holder = {}

            def do_typing_sp():
                c, res = run_driver(review.driver_bin, [
                    "--type-stream", "--pid", str(app_proc.pid),
                    "--text", typing_payload, "--cadence-ms", "125", "--log", str(key_log),
                ], timeout=90.0)
                type_holder["exit"] = c
                type_holder["result"] = res

            t_thread = threading.Thread(target=do_typing_sp)
            t_thread.start()
            time.sleep(0.4)  # timer-allow: let typing start before CLI burst

            during_taken = {"done": False}
            def on_applied_sp(idx, rec):
                if idx == 5 and not during_taken["done"]:
                    during_taken["done"] = True
                    screenshot(review.driver_bin, app_proc.pid, sdir / "during.png")

            cli_receipts = run_cli_burst(
                args.spiti_bin, daemon_sock, group_slug, "/same-paragraph",
                markers_10, args.burst_interval, base_cli_env, on_marker_applied=on_applied_sp,
            )
            t_thread.join(timeout=60.0)
            time.sleep(1.0)  # timer-allow: post-burst settle

            app_file = app_notes_dir / "same-paragraph.md"
            final_cli, final_app, converged = wait_for_sync_convergence(
                args.spiti_bin, daemon_sock, group_slug, "/same-paragraph", app_file, base_cli_env, timeout=10.0
            )
            _, final_ax = run_driver(review.driver_bin, ["--ax-state", str(app_proc.pid)])
            screenshot(review.driver_bin, app_proc.pid, sdir / "after.png")

            applied_markers = [r["marker"] for r in cli_receipts if r.get("phase") == "edit" and r.get("status") == "applied"]
            missing_cli = [m for m in applied_markers if m not in final_cli]
            missing_app = [m for m in applied_markers if m not in final_app]
            missing_tokens_cli = [tok for tok in local_tokens if tok not in final_cli]
            missing_tokens_app = [tok for tok in local_tokens if tok not in final_app]
            ax_value = final_ax.get("value", "") if isinstance(final_ax, dict) else ""
            tail_intact = all(typing_payload.strip() in text for text in (final_cli, final_app, ax_value))
            final_selection = final_ax.get("selected_location", -1) if isinstance(final_ax, dict) else -1
            first_paragraph_end = ax_value.find("\n")
            caret_in_first = 0 <= final_selection <= first_paragraph_end and final_ax.get("focused", False)
            typing_complete = (
                type_holder.get("exit") == 0
                and isinstance(type_holder.get("result"), dict)
                and type_holder["result"].get("chars_sent") == len(typing_payload)
            )
            alerts = final_ax.get("alert_texts", []) if isinstance(final_ax, dict) else []
            overlaps = compute_overlaps(cli_receipts, key_log)
            transient_loss = missing_receipted_insertions(cli_receipts)

            passed = (
                len(applied_markers) == 10 and not transient_loss and not missing_cli and not missing_app
                and not missing_tokens_cli and not missing_tokens_app and tail_intact and caret_in_first
                and typing_complete and converged and not alerts and overlaps["overlapping_cli_edits"] > 0
            )
            if not passed:
                report["overall_passed"] = False

            (sdir / "cli-receipts.json").write_text(json.dumps(cli_receipts, indent=2), encoding="utf-8")
            (sdir / "final-cli.md").write_text(final_cli, encoding="utf-8")
            (sdir / "final-app.md").write_text(final_app, encoding="utf-8")
            report["scenarios"]["same-paragraph"] = {
                "passed": passed, "applied_markers_count": len(applied_markers),
                "transient_loss": transient_loss, "missing_markers_cli": missing_cli,
                "missing_markers_app": missing_app, "missing_local_tokens_cli": missing_tokens_cli,
                "missing_local_tokens_app": missing_tokens_app, "tail_intact": tail_intact,
                "caret_in_first_paragraph": caret_in_first, "converged": converged,
                "alerts": alerts, "typing": type_holder, "overlaps": overlaps,
                "final_cli_text": final_cli, "final_app_text": final_app, "final_ax_value": ax_value,
            }

        if "clear-during-burst" in selected_scenarios:
            print("\n[harness] === Scenario 3: clear-during-burst ===", flush=True)
            sdir = review.out_dir / "clear-during-burst"
            sdir.mkdir(parents=True, exist_ok=True)
            nav = open_note_in_mac_app(app_sock, group_id, "/clear-during-burst")
            print(f"  [nav] {nav}", flush=True)
            time.sleep(0.8)  # timer-allow: navigation settle
            _, focus_state = run_driver(review.driver_bin, ["--focus-editor", "--pid", str(app_proc.pid), "--caret", "end"])
            print(f"  [focus] {json.dumps(focus_state)}", flush=True)
            time.sleep(0.3)  # timer-allow: focus settle
            screenshot(review.driver_bin, app_proc.pid, sdir / "before.png")

            key_log = sdir / "keys.jsonl"
            clear_holder: dict = {}
            clear_markers = [f"[burst {i:02d}]" for i in range(1, 7)]
            pre_clear_sentinels = [
                "PRE_CLEAR_ALPHA_SENTINEL", "PRE_CLEAR_BETA_SENTINEL",
                "[prior 01]", "[prior 02]",
                "trailing paragraph one.", "second paragraph content.", "[cli anchor]",
            ]
            app_file = app_notes_dir / "clear-during-burst.md"

            def clear_editor():
                c, res = run_driver(review.driver_bin, ["--select-all-delete", "--pid", str(app_proc.pid), "--log", str(key_log)], timeout=15.0)
                clear_holder["exit"] = c
                clear_holder["result"] = res
                print(f"  [clear] {json.dumps(res)}", flush=True)
                screenshot(review.driver_bin, app_proc.pid, sdir / "during.png")

            clear_thread = threading.Thread(target=clear_editor)

            def wait_for_delete_before_burst(idx):
                if idx == 1:
                    clear_thread.start()
                    if not wait_for_file_containing(key_log, '"event":"delete"', timeout=10.0):
                        clear_holder["error"] = "the editor driver did not post Delete"

            cli_receipts = run_cli_burst(
                args.spiti_bin, daemon_sock, group_slug, "/clear-during-burst",
                clear_markers, 1.5, base_cli_env, before_edit=wait_for_delete_before_burst,
            )
            clear_thread.join(timeout=30.0)
            time.sleep(2.0)  # timer-allow: post-clear sync settle

            final_cli, final_app, converged = wait_for_sync_convergence(
                args.spiti_bin, daemon_sock, group_slug, "/clear-during-burst", app_file, base_cli_env, timeout=10.0
            )
            _, final_ax = run_driver(review.driver_bin, ["--ax-state", str(app_proc.pid)])
            screenshot(review.driver_bin, app_proc.pid, sdir / "after.png")

            action = clear_holder.get("result")
            selected = action.get("selected", {}).get("value", "") if isinstance(action, dict) else ""
            after_delete = action.get("after", {}) if isinstance(action, dict) else {}
            clear_attempted = clear_holder.get("exit") == 0 and all(s in selected for s in pre_clear_sentinels)
            pre_clear_sentinels += [m for m in clear_markers if m in selected]
            unselected_applied = [r for r in cli_receipts if r.get("status") == "applied" and r["marker"] not in selected]
            concurrent_applied = [
                r["marker"] for r in unselected_applied
                if clear_attempted and 0 <= r["start_mono_ms"] - action["delete_mono_ms"] < 500
            ]
            expected_markers = [r["marker"] for r in unselected_applied]
            immediate_body = after_delete.get("value")
            visibly_cleared = clear_attempted and isinstance(immediate_body, str) and contains_only_markers(
                immediate_body, [m for m in expected_markers if m in immediate_body]
            )
            resurrected_cli = [s for s in pre_clear_sentinels if s in final_cli]
            resurrected_app = [s for s in pre_clear_sentinels if s in final_app]
            final_ax_val = final_ax.get("value", "") if isinstance(final_ax, dict) else ""
            resurrected_ax = [s for s in pre_clear_sentinels if s in final_ax_val]
            concurrent_insertions_cli = [m for m in clear_markers if m not in selected and m in final_cli]
            concurrent_insertions_app = [m for m in clear_markers if m not in selected and m in final_app]
            alerts = final_ax.get("alert_texts", []) if isinstance(final_ax, dict) else []

            title = "# Clear During Burst Test"
            passed = (
                visibly_cleared and bool(concurrent_applied)
                and final_cli.startswith(title + "\n") and final_app.startswith(title + "\n")
                and all(contains_only_markers(body, expected_markers) for body in (
                    final_cli.removeprefix(title), final_app.removeprefix(title), final_ax_val,
                ))
                and converged and final_ax.get("focused", False)
                and final_ax.get("selected_length") == 0
                and 0 <= final_ax.get("selected_location", -1) <= len(final_ax_val.encode("utf-16-le")) // 2
                and not alerts
            )
            if not passed:
                report["overall_passed"] = False

            (sdir / "cli-receipts.json").write_text(json.dumps(cli_receipts, indent=2), encoding="utf-8")
            (sdir / "final-cli.md").write_text(final_cli, encoding="utf-8")
            (sdir / "final-app.md").write_text(final_app, encoding="utf-8")
            report["scenarios"]["clear-during-burst"] = {
                "passed": passed, "resurrected_pre_clear_cli": resurrected_cli,
                "resurrected_pre_clear_app": resurrected_app, "resurrected_pre_clear_ax": resurrected_ax,
                "genuinely_concurrent_insertions_cli": concurrent_insertions_cli,
                "genuinely_concurrent_insertions_app": concurrent_insertions_app,
                "converged": converged, "alerts": alerts, "clear_action": clear_holder,
                "visibly_cleared": visibly_cleared, "concurrent_applied": concurrent_applied,
                "expected_unselected_markers": expected_markers,
                "final_cli_text": final_cli, "final_app_text": final_app, "final_ax_value": final_ax_val,
            }

        (review.out_dir / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
        print(f"\n[harness] Report written to {review.out_dir / 'report.json'}", flush=True)
        print(f"[harness] OVERALL PASSED = {report['overall_passed']}", flush=True)
        return 0 if report["overall_passed"] else 1
    except HUDDismissed as dismissed:
        print(f"[harness] {dismissed} Exiting with code {dismissed.exit_code}.", flush=True)
        return dismissed.exit_code
    finally:
        if hud is not None:
            hud.close()
        stop_process(app_proc)
        stop_process(daemon_proc)
        daemon_log.close()
        app_log.close()
        if not args.keep_runtime:
            if runtime_dir is not None:
                shutil.rmtree(runtime_dir, ignore_errors=True)
            if app_review_dir is not None:
                shutil.rmtree(app_review_dir, ignore_errors=True)
