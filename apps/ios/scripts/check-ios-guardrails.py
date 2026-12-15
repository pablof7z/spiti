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
  8. no-uitextview-sizethatfits: do not call uiView.sizeThatFits(...) inside UITextView UIViewRepresentable.sizeThatFits; use layoutManager.ensureLayout(for:) + layoutManager.usedRect(for:) + height caching.
  9. no-anyview-in-split-tree: do not use AnyView in WorkspaceSplitTreeView.swift; use the concrete recursive SplitNodeView struct.
  10. no-mirror-fullfsync: do not call .sync_all() on recoverable .md mirror files in crates/notes-peer/src/markdown.rs; SQLite WAL + file_projection.pending is authoritative.
  11. no-notesummary-in-sidebar-signature: do not construct NoteSummary(...) in WorkspaceSidebarTree.swift; use NoteSummary.explicitTitle(from:).
  12. no-raw-revisiontick-in-read-or-todos: pass store.linkMetadataTick to MarkdownReadView and key TodosView on store.todosRevisionTick instead of store.revisionTick.
  13. neutral-global-accent-color: keep AccentColor.colorset neutral monochrome so native chrome (dropdowns, labels, icons, carets) never inherits saturated blue; reserve Color.spitiAccent for primary actions only.

Inline exceptions require reason, expiry date, and human approval:
  // guardrail-allow(<rule>): <reason> (expires YYYY-MM-DD, approved: <name>)
"""

from __future__ import annotations

import datetime
import json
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


def strip_line_comment(line: str) -> str:
    return line.split("//", 1)[0]


def check_line_rule(
    rel: pathlib.Path,
    lineno: int,
    line: str,
    rule: str,
    guidance: str,
    today: datetime.date,
    errors: list[str],
) -> None:
    allowed, allow_err = is_allowed(line, rule, today)
    if allow_err:
        errors.append(f"{rel}:{lineno}: [{rule}] {allow_err}")
    elif not allowed:
        errors.append(f"{rel}:{lineno}: [{rule}] {guidance}")


def check_performance_guardrails(root: pathlib.Path) -> list[str]:
    today = datetime.date.today()
    errors: list[str] = []

    # 8. no-uitextview-sizethatfits
    spiti_dir = root / "apps" / "ios" / "Spiti"
    uitextview_sig_re = re.compile(r"\bfunc\s+sizeThatFits\b.*\bUITextView\b")
    uiview_stf_re = re.compile(r"\buiView\.sizeThatFits\s*\(")
    uitextview_guidance = (
        "Do not call uiView.sizeThatFits(...) inside UITextView UIViewRepresentable.sizeThatFits; "
        "it mutates textContainer.size.height to .greatestFiniteMagnitude and forces a full-document "
        "TextKit re-layout (~12.3 ms even with 0 edits). Use layoutManager.ensureLayout(for:) + "
        "layoutManager.usedRect(for:) with height caching instead."
    )
    if spiti_dir.is_dir():
        for swift_file in sorted(spiti_dir.rglob("*.swift")):
            rel = swift_file.relative_to(root)
            lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
            always_check = swift_file.name in {
                "SegmentedProseTextView.swift",
                "MarkdownReadView.swift",
            }
            in_uitextview_stf = False
            brace_depth = 0
            for lineno, line in enumerate(lines, start=1):
                code = strip_line_comment(line)
                if not in_uitextview_stf and uitextview_sig_re.search(code):
                    in_uitextview_stf = True
                    brace_depth = code.count("{") - code.count("}")
                elif in_uitextview_stf:
                    brace_depth += code.count("{") - code.count("}")
                    if brace_depth <= 0:
                        in_uitextview_stf = False

                if (always_check or in_uitextview_stf) and uiview_stf_re.search(code):
                    check_line_rule(
                        rel,
                        lineno,
                        line,
                        "no-uitextview-sizethatfits",
                        uitextview_guidance,
                        today,
                        errors,
                    )

    # 9. no-anyview-in-split-tree
    split_tree_file = spiti_dir / "WorkspaceSplitTreeView.swift"
    if split_tree_file.is_file():
        rel = split_tree_file.relative_to(root)
        anyview_re = re.compile(r"\bAnyView\b")
        anyview_guidance = (
            "Do not use AnyView in WorkspaceSplitTreeView.swift; type erasure defeats SwiftUI "
            "structural diffing across sibling split panes (2.57x cross-pane cascade). "
            "Use the concrete recursive SplitNodeView struct instead."
        )
        for lineno, line in enumerate(
            split_tree_file.read_text(encoding="utf-8", errors="replace").splitlines(),
            start=1,
        ):
            if anyview_re.search(strip_line_comment(line)):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-anyview-in-split-tree",
                    anyview_guidance,
                    today,
                    errors,
                )

    # 10. no-mirror-fullfsync
    markdown_rs = root / "crates" / "notes-peer" / "src" / "markdown.rs"
    if markdown_rs.is_file():
        rel = markdown_rs.relative_to(root)
        sync_all_re = re.compile(r"\.sync_all\s*\(")
        sync_all_guidance = (
            "Do not call .sync_all() on recoverable .md mirror files in crates/notes-peer/src/markdown.rs; "
            "each call triggers F_FULLFSYNC (~15 ms on Apple Silicon). SQLite WAL + "
            "file_projection.pending is already authoritative—use atomic rename/exchange without sync_all()."
        )
        for lineno, line in enumerate(
            markdown_rs.read_text(encoding="utf-8", errors="replace").splitlines(),
            start=1,
        ):
            if sync_all_re.search(strip_line_comment(line)):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-mirror-fullfsync",
                    sync_all_guidance,
                    today,
                    errors,
                )

    # 11. no-notesummary-in-sidebar-signature
    sidebar_tree_file = spiti_dir / "WorkspaceSidebarTree.swift"
    if sidebar_tree_file.is_file():
        rel = sidebar_tree_file.relative_to(root)
        note_summary_re = re.compile(r"\bNoteSummary\s*\(")
        note_summary_guidance = (
            "Do not construct NoteSummary(...) in WorkspaceSidebarTree.swift; it runs 26 regexes "
            "across every line of the document just to extract line 1's title. "
            "Use NoteSummary.explicitTitle(from:) instead."
        )
        for lineno, line in enumerate(
            sidebar_tree_file.read_text(encoding="utf-8", errors="replace").splitlines(),
            start=1,
        ):
            if note_summary_re.search(strip_line_comment(line)):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-notesummary-in-sidebar-signature",
                    note_summary_guidance,
                    today,
                    errors,
                )

    # 12. no-raw-revisiontick-in-read-or-todos
    raw_tick_re = re.compile(r"\bstore\.revisionTick\b")
    editor_file = spiti_dir / "SegmentedNoteEditor.swift"
    if editor_file.is_file():
        rel = editor_file.relative_to(root)
        read_view_call_re = re.compile(r"\bMarkdownReadView\s*\(")
        read_view_guidance = (
            "Pass store.linkMetadataTick (not store.revisionTick) to MarkdownReadView in "
            "SegmentedNoteEditor.swift so unrelated note edits do not bust read-mode caches."
        )
        in_read_view_call = False
        paren_depth = 0
        for lineno, line in enumerate(
            editor_file.read_text(encoding="utf-8", errors="replace").splitlines(),
            start=1,
        ):
            code = strip_line_comment(line)
            if not in_read_view_call:
                match = read_view_call_re.search(code)
                if match:
                    in_read_view_call = True
                    tail = code[match.start() :]
                    paren_depth = tail.count("(") - tail.count(")")
                    if raw_tick_re.search(tail):
                        check_line_rule(
                            rel,
                            lineno,
                            line,
                            "no-raw-revisiontick-in-read-or-todos",
                            read_view_guidance,
                            today,
                            errors,
                        )
                    if paren_depth <= 0:
                        in_read_view_call = False
            else:
                if raw_tick_re.search(code):
                    check_line_rule(
                        rel,
                        lineno,
                        line,
                        "no-raw-revisiontick-in-read-or-todos",
                        read_view_guidance,
                        today,
                        errors,
                    )
                paren_depth += code.count("(") - code.count(")")
                if paren_depth <= 0:
                    in_read_view_call = False

    todos_file = spiti_dir / "TodosView.swift"
    if todos_file.is_file():
        rel = todos_file.relative_to(root)
        todos_tick_guidance = (
            "Key TodosView's prepared cache and observation on store.todosRevisionTick "
            "(not store.revisionTick) so prose edits outside todo notes do not bust the Todos cache."
        )
        for lineno, line in enumerate(
            todos_file.read_text(encoding="utf-8", errors="replace").splitlines(),
            start=1,
        ):
            if raw_tick_re.search(strip_line_comment(line)):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-raw-revisiontick-in-read-or-todos",
                    todos_tick_guidance,
                    today,
                    errors,
                )

    return errors


def check_accent_color_guardrail(root: pathlib.Path) -> list[str]:
    errors: list[str] = []
    accent_json = root / "apps" / "ios" / "Spiti" / "Assets.xcassets" / "AccentColor.colorset" / "Contents.json"
    if accent_json.is_file():
        rel = accent_json.relative_to(root)
        try:
            payload = json.loads(accent_json.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"{rel}: [neutral-global-accent-color] invalid JSON: {exc}")
        else:
            for idx, entry in enumerate(payload.get("colors", [])):
                comps = entry.get("color", {}).get("components", {})
                try:
                    rgb = [float(comps["red"]), float(comps["green"]), float(comps["blue"])]
                except (KeyError, TypeError, ValueError):
                    continue
                if max(rgb) - min(rgb) > 0.05:
                    errors.append(
                        f"{rel}: [neutral-global-accent-color] color entry #{idx} is saturated "
                        f"(rgb={rgb}); keep global AccentColor neutral monochrome so native dropdowns, "
                        "icons, labels, and carets never inherit blue/accent tint. Use Color.spitiAccent "
                        "explicitly on primary action buttons (e.g. Save, Retry)."
                    )

    theme_file = root / "apps" / "ios" / "Spiti" / "SpitiTheme.swift"
    if theme_file.is_file():
        rel = theme_file.relative_to(root)
        text = theme_file.read_text(encoding="utf-8", errors="replace")
        if "0.980" in text or "0.922" in text:
            errors.append(
                f"{rel}: [neutral-global-accent-color] cobalt blue fallback detected in SpitiTheme.swift; "
                "use Hearth Terracotta for Color.spitiAccent."
            )

    spiti_dir = root / "apps" / "ios" / "Spiti"
    today = datetime.date.today()
    for swift_file in sorted(spiti_dir.rglob("*.swift")):
        rel = swift_file.relative_to(root)
        lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        for idx in range(len(lines) - 1):
            if ".toggleStyle(.switch)" in lines[idx] and ".tint(Color.spitiAccent)" in lines[idx + 1]:
                check_line_rule(
                    rel,
                    idx + 2,
                    lines[idx + 1],
                    "neutral-global-accent-color",
                    "Do not apply .tint(Color.spitiAccent) to Toggle switches; reserve Color.spitiAccent for primary action buttons.",
                    today,
                    errors,
                )

    return errors


def main(argv: list[str]) -> int:
    root = pathlib.Path(argv[1]).resolve() if len(argv) > 1 else ROOT
    errors = (
        check_swift_files(root)
        + check_performance_guardrails(root)
        + check_accent_color_guardrail(root)
        + check_pbxproj_sync(root)
    )
    if errors:
        print("Spiti iOS guardrails failed:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    print("Spiti iOS guardrails passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
