#!/usr/bin/env python3
"""One-off offline migration script converting legacy snake_case placement tokens
in `.settings.json` (`pinned_commands`) and Kanban Views (`openTarget`) to
canonical kebab-case `OpenDisposition` tokens from `schema/placement_vocabulary.json`.

Usage:
    python3 tools/migrate_placement_tokens.py <directory-or-file> [--dry-run]
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

LEGACY_DISPOSITION_MAP: dict[str, str] = {
    "current_pane": "current",
    "split_right": "split-right",
    "split_below": "split-down",
    "foreground_tab": "new-tab",
    "background_tab": "background-tab",
    "new_window": "new-window",
}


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
    for pin_id, pin in list(pins.items()):
        if not isinstance(pin, dict):
            continue
        # Migrate legacy top-level `path` to uniform `command_id: "workspace.open-uri"` + `arguments.uri`
        if "path" in pin and "command_id" not in pin:
            legacy_path = pin.pop("path")
            pin["command_id"] = "workspace.open-uri"
            args = pin.setdefault("arguments", {})
            if isinstance(args, dict):
                args["uri"] = legacy_path
            changed = True

        # Migrate legacy top-level `disposition` into `arguments.disposition` with canonical kebab-case token
        if "disposition" in pin:
            legacy_disp = pin.pop("disposition")
            if isinstance(legacy_disp, str) and legacy_disp.strip():
                canonical = LEGACY_DISPOSITION_MAP.get(legacy_disp.strip(), legacy_disp.strip())
                args = pin.setdefault("arguments", {})
                if isinstance(args, dict):
                    args["disposition"] = canonical
            changed = True

        # Migrate any snake_case token inside `arguments.disposition`
        args = pin.get("arguments")
        if isinstance(args, dict) and isinstance(args.get("disposition"), str):
            val = args["disposition"].strip()
            if val in LEGACY_DISPOSITION_MAP:
                args["disposition"] = LEGACY_DISPOSITION_MAP[val]
                changed = True

    if changed and not dry_run:
        path.write_text(json.dumps(data, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    return changed


OPEN_TARGET_RE = re.compile(
    r'("openTarget"\s*:\s*")(' + "|".join(re.escape(k) for k in LEGACY_DISPOSITION_MAP) + r')(")'
)


def migrate_markdown_views(path: Path, dry_run: bool) -> bool:
    try:
        raw_text = path.read_text(encoding="utf-8")
    except OSError:
        return False

    def _replace(match: re.Match[str]) -> str:
        return f"{match.group(1)}{LEGACY_DISPOSITION_MAP[match.group(2)]}{match.group(3)}"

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
