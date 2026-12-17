#!/usr/bin/env python3
"""Forward human edits on Mosaico-bound Spiti+ notes to their assigned agent."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time


def is_truthy_flag(value: object) -> bool:
    return value is True or (isinstance(value, str) and value.strip().lower() == "true")


def lookup_ci(mapping: dict, key: str) -> object:
    target = key.lower()
    for k, v in mapping.items():
        if isinstance(k, str) and k.lower() == target:
            return v
    return None


def load_nsec() -> str:
    env_nsec = os.environ.get("MOSAICO_NSEC", "").strip()
    if env_nsec:
        return env_nsec
    cfg_path = os.path.expanduser("~/.mosaico/config.json")
    if os.path.exists(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        key = str(cfg.get("mosaicoPrivateKey", "")).strip()
        if key:
            return key
    sibling = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mosaico-dispatch.nsec")
    if os.path.exists(sibling):
        with open(sibling, "r", encoding="utf-8") as f:
            key = f.read().strip()
        if key:
            return key
    raise RuntimeError("No Mosaico key found in MOSAICO_NSEC, ~/.mosaico/config.json, or mosaico-dispatch.nsec")


def main() -> int:
    payload = json.load(sys.stdin)
    fm = payload.get("frontmatter") or {}
    if not is_truthy_flag(lookup_ci(fm, "mosaico")):
        return 0
    if is_truthy_flag(lookup_ci(fm, "archived")):
        return 0
    raw_target = lookup_ci(fm, "mosaico-agent")
    target = raw_target.strip().lstrip("@") if isinstance(raw_target, str) else ""
    if not target:
        return 0

    group = payload.get("group_slug") or payload.get("group_name") or payload.get("group_id") or "personal"
    path = payload.get("path") or ""
    author = payload.get("author_name") or "Someone"
    added = payload.get("added_lines", 0)
    removed = payload.get("removed_lines", 0)
    diff = (payload.get("diff") or "").strip()

    header = f"[Spiti+] {author} edited {group}:{path} (+{added}/-{removed})"
    read_hint = f"Read: spiti read {path} --group {group}"

    if diff:
        inline = f"{header}\n{diff}"
        if len(inline) <= 580:
            message = inline
        else:
            diff_dir = os.path.expanduser("~/.spiti/daemon/diffs")
            os.makedirs(diff_dir, mode=0o700, exist_ok=True)
            safe_slug = re.sub(r"[^a-zA-Z0-9._-]+", "_", path).strip("_")[:60] or "note"
            ts = int(time.time())
            fd, patch_path = tempfile.mkstemp(prefix=f"{ts}-{safe_slug}-", suffix=".patch", dir=diff_dir)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(diff + "\n")
            footer = f"\n...\nFull diff: {patch_path}\n{read_hint}"
            budget = max(0, 580 - len(header) - 1 - len(footer))
            snippet = diff[:budget].rstrip()
            message = f"{header}\n{snippet}{footer}" if snippet else f"{header}{footer}"
    else:
        message = f"{header}\n{read_hint}"

    nsec = load_nsec()
    cmd = ["mosaico", "session", "send", "--nsec", nsec, target, "--message", "-"]
    res = subprocess.run(cmd, input=message, text=True, capture_output=True)
    if res.returncode != 0:
        sys.stderr.write(res.stderr or f"mosaico session send failed with exit {res.returncode}\n")
        return res.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
