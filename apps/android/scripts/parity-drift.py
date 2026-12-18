#!/usr/bin/env python3
"""Compute incremental Android parity drift from the recorded high-water mark."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
STATE_PATH = REPO_ROOT / "apps" / "android" / "parity-state.json"

SUBTRACTIVE_RE = re.compile(r"\b(delete|deleted|remove|removed|drop|dropped|rename|renamed|prune|pruned)\b", re.I)


def run_git(*args: str) -> str:
    res = subprocess.run(
        ["git", "-C", str(REPO_ROOT), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return res.stdout


def load_state() -> dict:
    if not STATE_PATH.exists():
        raise SystemExit(f"Missing parity state file: {STATE_PATH.relative_to(REPO_ROOT)}")
    return json.loads(STATE_PATH.read_text(encoding="utf-8"))


def save_state_atomic(state: dict) -> None:
    payload = json.dumps(state, indent=2) + "\n"
    fd, tmp_name = tempfile.mkstemp(dir=str(STATE_PATH.parent), prefix=".parity-state-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, STATE_PATH)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise


def collect_drift(watermark: str, target: str) -> dict:
    rev_range = f"{watermark}..{target}"
    target_sha = run_git("rev-parse", target).strip()
    raw = run_git("log", "--reverse", "--format=%H%x1f%cs%x1f%s", "--name-status", rev_range)

    commits = []
    current = None
    for line in raw.splitlines():
        if "\x1f" in line:
            if current is not None:
                commits.append(current)
            sha, date, subject = line.split("\x1f", 2)
            current = {
                "sha": sha[:10],
                "full_sha": sha,
                "date": date,
                "subject": subject,
                "buckets": set(),
                "specs": set(),
                "subtractive": bool(SUBTRACTIVE_RE.search(subject)),
            }
        elif line.strip() and current is not None:
            parts = line.split("\t")
            status = parts[0]
            paths = parts[1:]
            if status.startswith("D") or status.startswith("R"):
                current["subtractive"] = True
            for path in paths:
                if path.startswith("crates/notes-peer/"):
                    current["buckets"].add("shared-rust")
                elif path.startswith("apps/ios/"):
                    current["buckets"].add("ios-lead")
                elif path.startswith("apps/android/"):
                    current["buckets"].add("android")
                elif path.startswith("specs/"):
                    current["buckets"].add("specs")
                    parts_spec = path.split("/")
                    if len(parts_spec) >= 2:
                        current["specs"].add(parts_spec[1])

    if current is not None:
        commits.append(current)

    ios_only = []
    shared_rust = []
    subtractive = []
    android_touched = []
    changed_specs: set[str] = set()

    for c in commits:
        entry = {"sha": c["sha"], "date": c["date"], "subject": c["subject"]}
        changed_specs.update(c["specs"])
        if "android" in c["buckets"]:
            android_touched.append(entry)
        if "shared-rust" in c["buckets"]:
            shared_rust.append(entry)
        if "ios-lead" in c["buckets"] and "android" not in c["buckets"]:
            ios_only.append(entry)
        if c["subtractive"] and ("ios-lead" in c["buckets"] or "shared-rust" in c["buckets"] or "specs" in c["buckets"]):
            subtractive.append(entry)

    return {
        "high_water_mark": watermark,
        "target": target,
        "target_sha": target_sha,
        "total_commits": len(commits),
        "changed_specs": sorted(changed_specs),
        "shared_rust_commits": shared_rust,
        "ios_only_commits": ios_only,
        "subtractive_commits": subtractive,
        "android_commits": android_touched,
    }


def print_markdown(drift: dict, capabilities: dict, limit: int) -> None:
    print(f"# Android parity drift ({drift['high_water_mark'][:10]}..{drift['target_sha'][:10]})")
    print()
    print(f"- Total commits in range: {drift['total_commits']}")
    print(f"- Changed specs: {len(drift['changed_specs'])}")
    print(f"- Shared Rust (`crates/notes-peer`) commits: {len(drift['shared_rust_commits'])}")
    print(f"- iOS-only commits (Android untouched): {len(drift['ios_only_commits'])}")
    print(f"- Subtractive or rename commits: {len(drift['subtractive_commits'])}")
    print(f"- Android commits in range: {len(drift['android_commits'])}")
    print()

    if drift["changed_specs"]:
        print("## Changed specs")
        for spec in drift["changed_specs"]:
            print(f"- `specs/{spec}`")
        print()

    divergences = {
        k: v for k, v in capabilities.items() if v.get("status") == "intentional-divergence"
    }
    if divergences:
        print("## Recorded intentional divergences")
        for name, meta in sorted(divergences.items()):
            print(f"- `{name}`: {meta.get('rationale', '')}")
        print()

    def render_section(title: str, items: list[dict]) -> None:
        print(f"## {title} ({len(items)})")
        shown = items[-limit:] if limit > 0 else items
        if len(shown) < len(items):
            print(f"Showing latest {len(shown)} of {len(items)}. Pass `--limit 0` for all.")
        for item in shown:
            print(f"- `{item['sha']}` ({item['date']}) {item['subject']}")
        print()

    render_section("Shared Rust changes (check UniFFI rebuild)", drift["shared_rust_commits"])
    render_section("Subtractive and rename commits (check dead Android code)", drift["subtractive_commits"])
    render_section("iOS-only commits (candidate parity gaps)", drift["ios_only_commits"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", default="origin/master", help="Git ref to compare against (default: origin/master)")
    parser.add_argument("--limit", type=int, default=30, help="Max commits per section in markdown output (0 = all)")
    parser.add_argument("--json", action="store_true", help="Emit JSON instead of markdown")
    parser.add_argument("--advance", metavar="REF", help="Advance high_water_mark in parity-state.json to the resolved SHA of REF")
    parser.add_argument("--note", default="", help="Optional note to store with --advance")
    args = parser.parse_args()

    state = load_state()

    if args.advance:
        resolved = run_git("rev-parse", "--verify", f"{args.advance}^{{commit}}").strip()
        state["high_water_mark"] = resolved
        if args.note:
            state["high_water_mark_note"] = args.note
        save_state_atomic(state)
        print(f"Updated high_water_mark to {resolved} in {STATE_PATH.relative_to(REPO_ROOT)}")
        return 0

    drift = collect_drift(state["high_water_mark"], args.target)
    if args.json:
        print(json.dumps({"drift": drift, "capabilities": state.get("capabilities", {})}, indent=2))
    else:
        print_markdown(drift, state.get("capabilities", {}), args.limit)
    return 0


if __name__ == "__main__":
    sys.exit(main())
