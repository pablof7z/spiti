#!/usr/bin/env python3
"""
Real-app Mac Catalyst typing performance harness for Spiti+.

Launches the actual Release Spiti.app in a strictly isolated /tmp storage directory
(SPITI_BENCHMARK_ISOLATED=1: zero sync, zero presence, zero hooks, zero EventKit,
zero command-server sockets), seeds it from either a read-only SQLite snapshot of a
real Spiti group (`group:personal`, `db:/path/to/workspace.sqlite`) or a complex
synthetic workspace (`complex-mixed`), drives real typing inside the running app,
samples the live process with `/usr/bin/sample`, and reports/checks hotspot budgets.
"""

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path


def run_checked(cmd, **kwargs):
    res = subprocess.run(cmd, **kwargs)
    if res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}")
    return res


def resolve_group_db(group_name: str) -> Path:
    base = Path.home() / "spiti" / "groups" / group_name / "workspace.sqlite"
    if base.exists():
        return base.resolve()
    raise FileNotFoundError(f"Could not find group SQLite at {base}")


def prepare_fixture(fixture: str, scratch_dir: Path, open_path: str | None) -> str:
    scratch_dir.mkdir(parents=True, exist_ok=True)
    if fixture.startswith("group:") or fixture.startswith("db:"):
        if fixture.startswith("group:"):
            src_db = resolve_group_db(fixture.split(":", 1)[1])
        else:
            src_db = Path(fixture.split(":", 1)[1]).expanduser().resolve()
        if not src_db.exists():
            raise FileNotFoundError(f"Source DB not found: {src_db}")
        dst_db = scratch_dir / "workspace.sqlite"
        # Read-only consistent SQLite backup (never mutates live DB or WAL)
        run_checked([
            "sqlite3", "-readonly", str(src_db), f".backup '{dst_db}'"
        ])
        return open_path or "projects/spiti/work/optimizations/README.md"
    elif fixture == "complex-mixed":
        notes_dir = scratch_dir / "notes"
        notes_dir.mkdir(parents=True, exist_ok=True)
        # Seed a realistic 400-note workspace with nested folders, settings, checklists, tags, and a rich table note.
        folders = ["projects", "daily", "areas", "contacts", "archive"]
        for f in folders:
            (notes_dir / f).mkdir(exist_ok=True)
            (notes_dir / f / ".settings.json").write_text(
                json.dumps({"appearance": {"bodyFont": "default"}}), encoding="utf-8"
            )
        rows = "\n".join(
            f"| Row {i} | **Item {i}** with [[projects/note-{i % 50}.md|Note {i % 50}]] | #tag{i % 7} | Status {i % 4} |"
            for i in range(25)
        )
        target_rel = open_path or "projects/table-and-prose.md"
        target_file = notes_dir / target_rel
        target_file.parent.mkdir(parents=True, exist_ok=True)
        target_file.write_text(
            f"# Complex Table & Prose Benchmark\n\n"
            f"| Col A | Col B | Tag | Status |\n"
            f"| --- | --- | --- | --- |\n"
            f"{rows}\n\n"
            f"## Active Typing Section\n\n"
            f"This paragraph sits right below a 25-row Markdown table inside a 400-note workspace.\n",
            encoding="utf-8",
        )
        for i in range(400):
            folder = folders[i % len(folders)]
            p = notes_dir / folder / f"note-{i:03d}.md"
            p.write_text(
                f"---\nstatus: planning\nshort-description: Synthetic note {i}\n---\n\n"
                f"# Note {i}\n\nBody text for note {i} with #tag{i % 9} and [[{folders[(i+1)%len(folders)]}/note-{(i+1)%400:03d}.md|Next]].\n\n"
                f"- [ ] Task {i}\n",
                encoding="utf-8",
            )
        (notes_dir / "README.md").write_text("# Home\n\nBenchmark workspace.\n", encoding="utf-8")
        return target_rel
    else:
        raise ValueError(f"Unknown fixture '{fixture}'. Use group:<name>, db:<path>, or complex-mixed.")


def parse_sample(sample_path: Path) -> dict:
    lines = sample_path.read_text(errors="replace").splitlines(keepends=True)
    start_idx = next(i for i, l in enumerate(lines) if l.startswith("Call graph:")) + 1
    end_idx = next(i for i, l in enumerate(lines) if l.startswith("Total number in stack"))
    thread_starts = [i for i in range(start_idx, end_idx) if re.match(r"^    \d+\s+Thread_", lines[i])]
    thread_starts.append(end_idx)
    line_re = re.compile(r"^([ +|!:]+)(\d+)\s+(.*)$")

    def parse_tree(tlines):
        root = None
        stack = []
        for l in tlines:
            m = line_re.match(l.rstrip("\n"))
            if not m:
                continue
            depth, count, sym = len(m.group(1)), int(m.group(2)), m.group(3)
            node = {"depth": depth, "count": count, "sym": sym, "children": []}
            while stack and stack[-1]["depth"] >= depth:
                stack.pop()
            if stack:
                stack[-1]["children"].append(node)
            else:
                root = node
            stack.append(node)
        return root

    mt_root = parse_tree(lines[thread_starts[0]:thread_starts[1]])

    def sum_first(node, pred):
        if pred(node["sym"]):
            return node["count"]
        return sum(sum_first(ch, pred) for ch in node["children"])

    total_mt = mt_root["count"]
    idle_mt = sum_first(mt_root, lambda s: "__CFRunLoopServiceMachPort" in s)
    active_mt = total_mt - idle_mt

    spiti_entry = defaultdict(int)
    def walk_spiti(node, inside=False):
        is_spiti = "(in Spiti)" in node["sym"] and "main  (in Spiti)" not in node["sym"]
        if is_spiti and not inside:
            clean = re.sub(r"\s+\+\s+\d+\s+\[0x[0-9a-f]+\]", "", node["sym"])
            spiti_entry[clean] += node["count"]
        for ch in node["children"]:
            walk_spiti(ch, inside or is_spiti)

    walk_spiti(mt_root)

    subsystems = {
        "view_graph_render": sum_first(mt_root, lambda s: "ViewGraphRootValueUpdater.render" in s),
        "toolbar_bridge": sum_first(mt_root, lambda s: "ToolbarBridge.preferencesDidChange" in s),
        "markdown_inline_cell": sum_first(mt_root, lambda s: "MarkdownInlineCellView" in s),
        "workspace_document_screen_body": sum_first(mt_root, lambda s: "WorkspaceDocumentScreen.body" in s),
        "workspace_store_index": sum_first(mt_root, lambda s: "WorkspaceStore.index.getter" in s),
        "sidebar_layout": sum_first(mt_root, lambda s: "SidebarTreeCollectionView.layoutSubviews" in s),
        "menu_bar_rebuild": sum_first(mt_root, lambda s: "_rebuildRootCommandGroup" in s),
        "mac_title_size_that_fits": sum_first(mt_root, lambda s: "MacPlainTitleTextView.sizeThatFits" in s),
        "can_perform_action": sum_first(mt_root, lambda s: "canPerformAction" in s),
        "corenlp": sum_first(mt_root, lambda s: "CoreNLP" in s or "NLStringTokenizer" in s),
        "ui_kb_rti": sum_first(mt_root, lambda s: "UIKBRTIPartner" in s),
    }

    return {
        "main_thread_total": total_mt,
        "main_thread_idle": idle_mt,
        "main_thread_active": active_mt,
        "main_thread_active_pct": round(active_mt / max(total_mt, 1) * 100.0, 1),
        "subsystems": subsystems,
        "top_spiti_entries": [
            {"symbol": sym, "samples": cnt}
            for sym, cnt in sorted(spiti_entry.items(), key=lambda x: -x[1])[:15]
        ],
    }


def main():
    parser = argparse.ArgumentParser(description="Real-app Mac Catalyst typing perf harness")
    parser.add_argument("--fixture", default="group:personal", help="group:<name>, db:<path>, or complex-mixed")
    parser.add_argument("--open-path", default=None, help="Note path to open and type into")
    parser.add_argument("--duration", type=int, default=12, help="Autotype duration in seconds")
    parser.add_argument("--sample-seconds", type=int, default=10, help="/usr/bin/sample duration in seconds")
    parser.add_argument("--config", default="Release", choices=["Debug", "Release"])
    parser.add_argument("--skip-build", action="store_true", help="Reuse already-built Spiti.app in --derived-data")
    parser.add_argument("--derived-data", default=os.environ.get("VERIFY_SPITI_DERIVED_DATA"), help="Explicit DerivedData path (omit for isolated per-run scratch DerivedData that auto-cleans on exit)")
    parser.add_argument("--evidence-root", default=os.environ.get("VERIFY_SPITI_EVIDENCE_ROOT", "/tmp/verify-spiti-evidence"))
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[4]
    run_id = uuid.uuid4().hex[:12]
    scratch_dir = Path(f"/tmp/verify-spiti-scratch-{run_id}")
    owned_derived_data: Path | None = None
    if args.derived_data:
        derived_data_dir = Path(args.derived_data)
    else:
        if args.skip_build:
            print("Error: --skip-build requires --derived-data (or VERIFY_SPITI_DERIVED_DATA).", file=sys.stderr)
            sys.exit(2)
        owned_derived_data = Path(tempfile.mkdtemp(prefix="spiti-real-app-typing-dd.", dir="/tmp"))
        derived_data_dir = owned_derived_data
    ts = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    evidence_dir = Path(args.evidence_root) / f"{ts}-real-app-typing"
    evidence_dir.mkdir(parents=True, exist_ok=True)

    app_binary = derived_data_dir / "Build" / "Products" / f"{args.config}-maccatalyst" / "Spiti+.app" / "Contents" / "MacOS" / "Spiti"
    if not app_binary.exists():
        alt = derived_data_dir / "Build" / "Products" / f"{args.config}-maccatalyst" / "Spiti.app" / "Contents" / "MacOS" / "Spiti"
        if alt.exists():
            app_binary = alt

    def _handle_term(signum, _frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, _handle_term)

    try:
        target_note = prepare_fixture(args.fixture, scratch_dir, args.open_path)
        print(f"Fixture:      {args.fixture} -> {scratch_dir}")
        print(f"Target note:  {target_note}")

        if not args.skip_build or not app_binary.exists():
            print(f"Building real {args.config} Mac Catalyst Spiti app...")
            build_log = evidence_dir / "xcodebuild.log"
            with open(build_log, "w") as lf:
                res = subprocess.run([
                    "xcodebuild", "build",
                    "-project", str(repo_root / "apps/ios/Spiti.xcodeproj"),
                    "-scheme", "Spiti",
                    "-configuration", args.config,
                    "-derivedDataPath", str(derived_data_dir),
                    "-destination", "platform=macOS,variant=Mac Catalyst",
                    "CODE_SIGNING_ALLOWED=NO",
                ], stdout=lf, stderr=subprocess.STDOUT)
            if res.returncode != 0:
                print(f"Build failed! See {build_log}", file=sys.stderr)
                sys.exit(res.returncode)

        # Locate built binary
        products_dir = derived_data_dir / "Build" / "Products" / f"{args.config}-maccatalyst"
        candidates = [
            products_dir / "Spiti+.app" / "Contents" / "MacOS" / "Spiti",
            products_dir / "Spiti.app" / "Contents" / "MacOS" / "Spiti",
        ]
        app_binary = next((c for c in candidates if c.exists()), None)
        if app_binary is None:
            raise FileNotFoundError(f"Could not find built Spiti binary in {products_dir}")

        env = os.environ.copy()
        env["SPITI_BENCHMARK_ISOLATED"] = "1"
        env["SPITI_BENCHMARK_STORAGE_DIR"] = str(scratch_dir)
        env["SPITI_BENCHMARK_SUITE_ID"] = run_id
        env["SPITI_BENCHMARK_OPEN_PATH"] = target_note
        env["SPITI_BENCHMARK_AUTOTYPE_SECONDS"] = str(args.duration)

        print(f"Launching isolated real app: {app_binary}")
        proc = subprocess.Popen(
            [str(app_binary)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )

        ready_pid = None
        deadline = time.time() + 30
        import select
        while time.time() < deadline:
            if proc.poll() is not None:
                break
            rlist, _, _ = select.select([proc.stdout], [], [], 0.2)
            if not rlist:
                continue
            line = proc.stdout.readline()
            if not line:
                if proc.poll() is not None:
                    break
                continue
            line = line.strip()
            if line:
                print(f"[app] {line}", flush=True)
            m = re.match(r"^SPITI_BENCHMARK_READY pid=(\d+)$", line)
            if m:
                ready_pid = int(m.group(1))
                break

        if ready_pid is None:
            proc.terminate()
            try:
                out_rem, err_rem = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                out_rem, err_rem = proc.communicate()
            raise RuntimeError(f"App did not emit SPITI_BENCHMARK_READY within 30s.\nstdout:\n{out_rem[:1000]}\nstderr:\n{err_rem[:1000]}")

        sample_file = evidence_dir / "sample.txt"
        print(f"Sampling real Spiti process (pid={ready_pid}) for {args.sample_seconds}s @ 1ms...")
        run_checked(["sample", str(ready_pid), str(args.sample_seconds), "1", "-file", str(sample_file)])

        try:
            proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            proc.terminate()
            proc.wait(timeout=5)

        report = parse_sample(sample_file)
        report["fixture"] = args.fixture
        report["open_path"] = target_note
        report["config"] = args.config
        report["sample_seconds"] = args.sample_seconds
        report["evidence_dir"] = str(evidence_dir)

        summary_file = evidence_dir / "summary.json"
        summary_file.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print("\n=== REAL-APP TYPING PROFILE SUMMARY ===")
        print(json.dumps(report, indent=2))
    finally:
        shutil.rmtree(scratch_dir, ignore_errors=True)
        if owned_derived_data is not None:
            shutil.rmtree(owned_derived_data, ignore_errors=True)


if __name__ == "__main__":
    main()
