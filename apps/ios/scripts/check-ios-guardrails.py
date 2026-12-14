#!/usr/bin/env python3
"""Repository guardrails for Spiti+ iOS.

Enforces architectural and UX invariants learned from repeated corrections:
  1. no-ios-availability-guard: deployment target is iOS 26.0 (apps/ios/project.yml).
  2. no-custom-material-chrome: use native UIToolbar, .toolbar, or Menu instead of custom ultraThin/thin material chrome.
  3. no-legacy-editor-or-outline: BlockNoteEditor, Outline Mode, and note-properties menu were removed.
  4. single-codec-boundary: Segmented* views/sessions must go through SegmentedDocumentCodec, not MarkdownBlocks.parse.
  5. single-hashtag-parser: use WorkspaceHashtags.spans(in:) in WorkspaceIndex.swift instead of custom tag regexes.
  6. no-sync-reconcile-on-main: use WorkspaceStore.scheduleReconcileFolder() / reconcileFolderAsync() instead of synchronous reconcileFolder()/refreshFolder() from live UI/coordinator paths.
  7. pbxproj-in-sync: every Swift source file in Spiti/ and SpitiTests/ must match apps/ios/Spiti.xcodeproj/project.pbxproj.

Inline exceptions require reason, expiry date, and human approval:
  // guardrail-allow(<rule>): <reason> (expires YYYY-MM-DD, approved: <name>)
"""

from __future__ import annotations

import datetime
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
SPITI_DIR = ROOT / "apps" / "ios" / "Spiti"
TESTS_DIR = ROOT / "apps" / "ios" / "SpitiTests"
PBXPROJ = ROOT / "apps" / "ios" / "Spiti.xcodeproj" / "project.pbxproj"

ALLOW_RE = re.compile(
    r"guardrail-allow\(([a-z0-9-]+)\):\s*.+?\(expires\s+(\d{4}-\d{2}-\d{2}),\s*approved:\s*([^)]+)\)"
)


def is_allowed(line: str, rule: str, today: datetime.date) -> tuple[bool, str | None]:
    match = ALLOW_RE.search(line)
    if not match or match.group(1) != rule:
        return False, None
    try:
        expiry = datetime.date.fromisoformat(match.group(2))
    except ValueError:
        return False, f"invalid guardrail-allow expiry date '{match.group(2)}'"
    if expiry < today:
        return False, f"expired guardrail-allow({rule}) on {expiry.isoformat()}"
    if not match.group(3).strip():
        return False, f"missing human approver in guardrail-allow({rule})"
    return True, None


def check_swift_files(root: pathlib.Path) -> list[str]:
    spiti_dir = root / "apps" / "ios" / "Spiti"
    if not spiti_dir.is_dir():
        return [f"Missing directory: {spiti_dir}"]

    today = datetime.date.today()
    errors: list[str] = []

    patterns: list[tuple[str, re.Pattern[str], str, callable]] = [
        (
            "no-ios-availability-guard",
            re.compile(r"#available\(\s*iOS\s+(?:1\d|2[0-6])\b"),
            "Spiti targets iOS 26.0+ (apps/ios/project.yml); remove #available(iOS ...) and use native iOS 26 APIs directly.",
            lambda p: True,
        ),
        (
            "no-custom-material-chrome",
            re.compile(r"\.(?:ultraThinMaterial|thinMaterial)\b"),
            "Do not build custom chrome with .ultraThinMaterial/.thinMaterial; use native UIToolbar, SwiftUI .toolbar, or Menu (see apps/ios/DESIGN.md).",
            lambda p: True,
        ),
        (
            "no-legacy-editor-or-outline",
            re.compile(r"\b(?:BlockNoteEditor|PageOutlineEngine)\b|\"note-outline-mode\"|\"note-properties\""),
            "BlockNoteEditor, Outline Mode, and the '...' Properties menu item were removed; use SegmentedNoteEditor + SegmentedEditorSession (title focus opens Properties).",
            lambda p: True,
        ),
        (
            "single-codec-boundary",
            re.compile(r"\bMarkdownBlocks\.parse\b"),
            "Segmented editor views/sessions must not call MarkdownBlocks.parse directly; add or use a helper on SegmentedDocumentCodec (apps/ios/Spiti/SegmentedDocumentCodec.swift).",
            lambda p: p.name.startswith("Segmented") and p.name != "SegmentedDocumentCodec.swift",
        ),
        (
            "single-hashtag-parser",
            re.compile(r"\btagRegex\b|#\[A-Za-z0-9"),
            "Do not duplicate hashtag regexes; use WorkspaceHashtags.spans(in:) in apps/ios/Spiti/WorkspaceIndex.swift.",
            lambda p: p.name != "WorkspaceIndex.swift",
        ),
        (
            "no-sync-reconcile-on-main",
            re.compile(r"\.\s*(?:reconcileFolder|refreshFolder)\s*\("),
            "Do not call synchronous reconcileFolder()/refreshFolder() from live UI or coordinator code; use WorkspaceStore.scheduleReconcileFolder() or reconcileFolderAsync() so folder reconciliation runs off @MainActor.",
            lambda p: p.name != "WorkspaceStore.swift",
        ),
    ]

    for swift_file in sorted(spiti_dir.rglob("*.swift")):
        rel = swift_file.relative_to(root)
        lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        for lineno, line in enumerate(lines, start=1):
            for rule, regex, guidance, predicate in patterns:
                if not predicate(swift_file):
                    continue
                if regex.search(line):
                    allowed, allow_err = is_allowed(line, rule, today)
                    if allow_err:
                        errors.append(f"{rel}:{lineno}: [{rule}] {allow_err}")
                    elif not allowed:
                        errors.append(f"{rel}:{lineno}: [{rule}] {guidance}")

    return errors


def check_pbxproj_sync(root: pathlib.Path) -> list[str]:
    pbxproj = root / "apps" / "ios" / "Spiti.xcodeproj" / "project.pbxproj"
    if not pbxproj.is_file():
        return [f"Missing Xcode project file: {pbxproj}"]

    pbx_text = pbxproj.read_text(encoding="utf-8", errors="replace")
    errors: list[str] = []

    for rel_dir in ("apps/ios/Spiti", "apps/ios/SpitiTests"):
        directory = root / rel_dir
        if not directory.is_dir():
            continue
        for swift_file in sorted(directory.glob("*.swift")):
            name = swift_file.name
            if f"/* {name} */" not in pbx_text and f"path = {name};" not in pbx_text:
                errors.append(
                    f"{rel_dir}/{name}: [pbxproj-in-sync] Swift file is missing from apps/ios/Spiti.xcodeproj/project.pbxproj; run `xcodegen generate --spec apps/ios/project.yml`."
                )

    return errors


def main(argv: list[str]) -> int:
    root = pathlib.Path(argv[1]).resolve() if len(argv) > 1 else ROOT
    errors = check_swift_files(root) + check_pbxproj_sync(root)
    if errors:
        print("Spiti iOS guardrails failed:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    print("Spiti iOS guardrails passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
