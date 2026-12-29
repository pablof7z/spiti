#!/usr/bin/env python3
"""One-off offline migration script converting older placement tokens and separate
split-size entries in `.settings.json` (`pinned_commands`) and Kanban Views (`openTarget`)
to canonical single-token `Disposition` values from `schema/placement_vocabulary.json`.

Usage:
    python3 tools/migrate_placement_tokens.py <directory-or-file> [--dry-run]
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

PRIOR_DISPOSITION_MAP: dict[str, str] = {
    "current_pane": "current",
    "split_right": "split-right",
    "split_below": "split-down",
    "foreground_tab": "new-tab",
    "background_tab": "background-tab",
    "new_window": "new-window",
}

SPLIT_KINDS: set[str] = {"split-right", "split-left", "split-down", "split-up"}


def migrate_settings_json(path: Path, dry_run: bool) -> bool:
    try:
        raw_text = path.read_text(encoding="utf-8")
        data = json.loads(raw_text)
    except (OSError, json.JSONDecodeError):
        return False
    if not isinstance(data, dict):
        return False

    pins = data.get("pinned_commands")
    if not isinstance(pins, dict):
        return False

    changed = False
    for _, pin in list(pins.items()):
        if not isinstance(pin, dict):
            continue
        if "path" in pin and "command_id" not in pin:
            prior_path = pin.pop("path")
            pin["command_id"] = "workspace.open-uri"
            args = pin.setdefault("arguments", {})
            if isinstance(args, dict):
                args["uri"] = prior_path
            changed = True

        if "disposition" in pin:
            prior_disp = pin.pop("disposition")
            if isinstance(prior_disp, str) and prior_disp.strip():
                canonical = PRIOR_DISPOSITION_MAP.get(prior_disp.strip(), prior_disp.strip())
                args = pin.setdefault("arguments", {})
                if isinstance(args, dict):
                    args["disposition"] = canonical
            changed = True

        args = pin.get("arguments")
        if isinstance(args, dict):
            if isinstance(args.get("disposition"), str):
                val = args["disposition"].strip()
                if val in PRIOR_DISPOSITION_MAP:
                    args["disposition"] = PRIOR_DISPOSITION_MAP[val]
                    changed = True

            if "split-size" in args:
                raw_size = args.pop("split-size")
                disp_val = args.get("disposition")
                if (
                    isinstance(raw_size, str)
                    and raw_size.strip()
                    and isinstance(disp_val, str)
                    and disp_val.strip() in SPLIT_KINDS
                ):
                    args["disposition"] = f"{disp_val.strip()}:{raw_size.strip()}"
                changed = True

    if changed and not dry_run:
        path.write_text(json.dumps(data, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    return changed


OPEN_TARGET_RE = re.compile(
    r'("openTarget"\s*:\s*")(' + "|".join(re.escape(k) for k in PRIOR_DISPOSITION_MAP) + r')(")'
)


def migrate_markdown_views(path: Path, dry_run: bool) -> bool:
    try:
        raw_text = path.read_text(encoding="utf-8")
    except OSError:
        return False

    def _replace(match: re.Match[str]) -> str:
        return f"{match.group(1)}{PRIOR_DISPOSITION_MAP[match.group(2)]}{match.group(3)}"

    updated, count = OPEN_TARGET_RE.subn(_replace, raw_text)
    if count > 0:
        if not dry_run:
            path.write_text(updated, encoding="utf-8")
        return True
    return False


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", type=Path, help="Workspace directory or file to migrate")
    parser.add_argument("--dry-run", action="store_true", help="Report files that would change without writing")
    args = parser.parse_args(argv)

    target: Path = args.target
    if not target.exists():
        print(f"error: path does not exist: {target}", file=sys.stderr)
        return 1

    files = [target] if target.is_file() else sorted(target.rglob("*"))
    migrated: list[Path] = []
    for file_path in files:
        if not file_path.is_file():
            continue
        if file_path.name == ".settings.json":
            if migrate_settings_json(file_path, dry_run=args.dry_run):
                migrated.append(file_path)
        elif file_path.suffix.lower() == ".md":
            if migrate_markdown_views(file_path, dry_run=args.dry_run):
                migrated.append(file_path)

    verb = "Would migrate" if args.dry_run else "Migrated"
    for p in migrated:
        print(f"{verb}: {p}")
    print(f"Total: {len(migrated)} file(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
