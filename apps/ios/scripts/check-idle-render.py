#!/usr/bin/env python3
"""Exercise Spiti+ on a disposable simulator and report recurring idle view updates."""

import argparse
from bisect import bisect_right
from collections import defaultdict
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import signal
from statistics import median
import subprocess
import sys
import tempfile
import time
import uuid
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[3]
PROJECT = ROOT / "apps/ios/Spiti.xcodeproj"
TEST = "SpitiUIReviewTests/IdleRenderWorkflowTests/testRecordIdleWindows"
SYNC_NAME = "sync-completed"
SUBSYSTEM = "app.pfer.spiti.idle-render"
IDLE_SCREENS = {"home", "contacts", "note", "page-settings"}


def run(*arguments, capture=False, **kwargs):
    return subprocess.run(arguments, check=True, cwd=ROOT, text=True,
                          stdout=subprocess.PIPE if capture else None, **kwargs).stdout


def trace_rows(trace, schema, output):
    run("xcrun", "xctrace", "export", "--input", trace,
        "--xpath", f'/trace-toc/run/data/table[@schema="{schema}"]', "--output", output)
    for table in ET.parse(output).getroot().findall("node"):
        columns = [column.findtext("mnemonic") for column in table.findall("schema/col")]
        refs = {item.attrib["id"]: item for item in table.iter() if "id" in item.attrib}
        for row in table.findall("row"):
            yield dict(zip(columns, (refs.get(item.get("ref"), item) for item in row)))


def formatted(element):
    return element.get("fmt") or element.text or ""


def recurring_views(events, completions):
    bursts = defaultdict(list)
    for timestamp, view in sorted(events):
        starts = bursts[view]
        if not starts or timestamp - starts[-1] > 0.15:
            starts.append(timestamp)

    recurring = []
    for view, starts in bursts.items():
        gaps = [right - left for left, right in zip(starts, starts[1:])]
        if len(gaps) < 2:
            continue
        period = median(gaps)
        matching = sum(abs(gap - period) <= 0.20 * period for gap in gaps)
        if matching >= 2 and matching / len(gaps) >= 0.75:
            near_sync = 0
            for start in starts:
                index = bisect_right(completions, start) - 1
                if index >= 0 and start - completions[index] <= 0.15:
                    near_sync += 1
            recurring.append({"view": view, "bursts": len(starts),
                              "period_seconds": round(period, 3), "bursts_after_sync": near_sync})
    return sorted(recurring, key=lambda item: (-item["bursts"], item["view"]))


def report(output):
    trace = output / "idle.trace"
    toc = ET.fromstring(run("xcrun", "xctrace", "export", "--input", trace, "--toc", capture=True))
    summary = toc.find("./run/info/summary")
    origin = datetime.fromisoformat(summary.findtext("start-date")).timestamp()
    duration = float(summary.findtext("duration"))

    attachments = output / "attachments"
    run("xcrun", "xcresulttool", "export", "attachments", "--path", output / "ui.xcresult",
        "--output-path", attachments)
    manifest = json.loads((attachments / "manifest.json").read_text())
    window_files = [
        item["exportedFileName"] for test in manifest for item in test["attachments"]
        if item["suggestedHumanReadableName"].startswith("idle-render-windows")
    ]
    if len(window_files) != 1:
        raise ValueError(f"expected one XCTest window attachment, found {len(window_files)}")
    windows = json.loads((attachments / window_files[0]).read_text())
    if len(windows) != 5 or {window["name"] for window in windows} != IDLE_SCREENS | {"control"}:
        raise ValueError("the test must supply each idle screen and one control window")

    completions = []
    events = []
    processes = set()
    for row in trace_rows(trace, "os-signpost", output / "signposts.xml"):
        if formatted(row["subsystem"]) != SUBSYSTEM:
            continue
        processes.add(row["process"].findtext("pid"))
        name = formatted(row["name"])
        timestamp = int(row["time"].text) / 1e9
        if name == SYNC_NAME:
            completions.append(timestamp)
        else:
            events.append((timestamp, name))
    if len(processes) != 1 or None in processes:
        raise ValueError("the trace must contain markers from one Spiti process")
    missing = (IDLE_SCREENS | {"workspace"}) - {name for _, name in events}
    if missing:
        raise ValueError(f"missing view markers: {', '.join(sorted(missing))}")
    completions.sort()

    results = []
    control_updates = 0
    for window in windows:
        start, end = window["start"] - origin, window["end"] - origin
        name = window["name"]
        if not 0 <= start < end <= duration:
            raise ValueError(f"{name} fell outside the trace")
        window_events = [(t, view) for t, view in events if start <= t < end]
        if name == "control":
            control_updates = sum(view == "note" for _, view in window_events)
            if not control_updates:
                raise ValueError("the remote edit produced no recorded note evaluations")
            print(f"Remote edit: {control_updates} recorded note evaluations")
            continue
        polls = sum(start <= completion < end for completion in completions)
        if polls < 3:
            raise ValueError(f"{name} had {polls} completed sync polls, expected at least 3")
        found = recurring_views(window_events, completions)
        results.append({"screen": name, "completed_polls": polls, "updates": len(window_events),
                        "recurring_views": found})
        print(f"{name}: {polls} sync polls, {len(window_events)} view updates, {len(found)} recurring signatures")
        for item in found:
            print(f"  {item['bursts']} bursts every ~{item['period_seconds']}s "
                  f"({item['bursts_after_sync']} just after sync)  {item['view']}")
    (output / "report.json").write_text(json.dumps({
        "idle_screens": results,
        "remote_edit_updates": control_updates,
    }, indent=2) + "\n")


def record(simulator, output, test_run, fixture):
    build = test_run.parent / "Debug-iphonesimulator" / "Spiti.app"
    run("xcrun", "simctl", "install", simulator, build)
    launch_env = {
        **os.environ,
        "SIMCTL_CHILD_SPITI_UI_REVIEW_ID": str(uuid.uuid4()),
        "SIMCTL_CHILD_SPITI_PEER_REVIEW": "1",
        "SIMCTL_CHILD_SPITI_IDLE_RENDER_REVIEW": "1",
    }
    trace_log = output / "xctrace.log"
    with trace_log.open("ab") as log:
        recorder = None
        try:
            for attempt in range(3):
                launch = run("xcrun", "simctl", "launch", simulator, "app.pfer.spiti",
                             capture=True, env=launch_env)
                pid = int(launch.rsplit(":", 1)[1].strip())
                offset = trace_log.stat().st_size
                recorder = subprocess.Popen(
                    ["xcrun", "xctrace", "record", "--device", simulator, "--template", "Logging",
                     "--attach", str(pid), "--time-limit", "3m", "--no-prompt",
                     "--output", str(output / "idle.trace")],
                    stdout=log, stderr=subprocess.STDOUT,
                )
                deadline = time.monotonic() + 60
                while recorder.poll() is None:
                    attempt_log = trace_log.read_bytes()[offset:]
                    if b"Ctrl-C to stop the recording" in attempt_log:
                        break
                    if time.monotonic() >= deadline:
                        raise RuntimeError(f"trace did not start, see {trace_log}")
                    time.sleep(0.25)
                attempt_log = trace_log.read_bytes()[offset:]
                if b"Ctrl-C to stop the recording" in attempt_log:
                    break
                if attempt == 2 or b"Cannot find process for provided pid" not in attempt_log:
                    raise RuntimeError(f"trace did not start, see {trace_log}")
                # The simulator can return a PID before Instruments can see it.
                time.sleep(2)
            run("xcodebuild", "test-without-building", "-xctestrun", test_run,
                "-destination", f"platform=iOS Simulator,id={simulator}", "-parallel-testing-enabled",
                "NO", f"-only-testing:{TEST}", "-resultBundlePath", output / "ui.xcresult",
                env={**os.environ, "TEST_RUNNER_SPITI_IDLE_RENDER_FIXTURE": str(fixture)},
                timeout=165)
            if recorder.poll() is None:
                recorder.send_signal(signal.SIGINT)
            status = recorder.wait(timeout=60)
        finally:
            if recorder is not None and recorder.poll() is None:
                # Preserve the XCT failure and leave the recorder no longer running.
                recorder.send_signal(signal.SIGINT)
                try:
                    recorder.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    recorder.kill()
                    recorder.wait()
        if status != 0:
            raise RuntimeError(f"trace recording exited {status}, see {trace_log}")


def fixture_binary():
    artifacts = run("cargo", "build", "--locked", "-p", "notes-peer", "--example",
                    "idle_render_review", "--message-format=json", capture=True, timeout=600)
    for line in artifacts.splitlines():
        message = json.loads(line)
        if (message.get("reason") == "compiler-artifact"
                and message["target"]["name"] == "idle_render_review"
                and message.get("executable")):
            return message["executable"]
    raise ValueError("cargo did not produce the idle render fixture")


def exercise(simulator, output, test_run, fixture_executable):
    with tempfile.TemporaryDirectory(prefix="spiti-idle-render-") as directory:
        fixture = Path(directory) / "peer"
        fixture_log = output / "fixture.log"
        with fixture_log.open("w") as log:
            peer = subprocess.Popen([fixture_executable, str(fixture)], stdout=log, stderr=subprocess.STDOUT)
            try:
                deadline = time.monotonic() + 30
                while not (fixture / "invite").is_file():
                    if peer.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError(f"loopback peer did not become ready, see {fixture_log}")
                    time.sleep(0.1)
                record(simulator, output, test_run, fixture)
            finally:
                if peer.poll() is None:
                    peer.terminate()
                    try:
                        peer.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        peer.kill()
                        peer.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new directory for the trace, XCTest results, and JSON report")
    parser.add_argument("--runtime", default="com.apple.CoreSimulator.SimRuntime.iOS-26-5",
                        help="installed iOS simulator runtime identifier")
    parser.add_argument("--device-type", default="com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                        help="simulator device type compatible with the runtime")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True)
    fixture_executable = fixture_binary()
    exported_products = Path(tempfile.mkdtemp(prefix="spiti-idle-render-products.", dir="/tmp"))
    simulator = run("xcrun", "simctl", "create", "Spiti Idle Render Review",
                    args.device_type, args.runtime, capture=True).strip()
    try:
        run("xcrun", "simctl", "boot", simulator)
        run(str(ROOT / "tools/xcode-verify"), "--export-product", f".={exported_products}",
            "build-for-testing", "-project", PROJECT, "-scheme", "SpitiUIReview",
            "-configuration", "Debug", "-destination", f"platform=iOS Simulator,id={simulator}",
            "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO")
        run("xcrun", "simctl", "bootstatus", simulator, "-b", timeout=600)
        test_run, = exported_products.glob("*.xctestrun")
        exercise(simulator, output, test_run, fixture_executable)
        report(output)
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", simulator], check=False)
        subprocess.run(["xcrun", "simctl", "delete", simulator], check=False)
        shutil.rmtree(exported_products, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Idle render review failed: {error}")
