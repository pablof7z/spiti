#!/usr/bin/env python3
"""Repository guardrails for Spiti+ iOS.

Enforces architectural and UX invariants learned from repeated corrections:
  1. no-ios-availability-guard: deployment target is iOS 26.0 (apps/ios/project.yml).
  2. no-custom-material-chrome: use native UIToolbar, .toolbar, or Menu instead of custom ultraThin/thin material chrome.
  3. no-legacy-editor-or-outline: BlockNoteEditor, Outline Mode, Edit Raw Markdown (`MarkdownReadView`, `MarkdownReadBlock`, `EditorInteractionMode`), attached views (`SavedViewDest`, `personal-views.json`), in-app Agent (`AgentBackend`, `AgentAuthSigner`, `AgentSSEParser`, `AgentChatView`, `AgentSessionsView`, `AgentStore`), Calendar Week/EventCreation (`CalendarEventCreation`, `CalendarWeekView`, `CalendarTimedColumnView`), and note-properties menu were removed.
  4. single-codec-boundary: Segmented* views/sessions must go through SegmentedDocumentCodec, not MarkdownBlocks.parse.
  5. single-hashtag-parser: use WorkspaceHashtags.spans(in:) in WorkspaceIndex.swift instead of custom tag regexes.
  6. no-sync-reconcile-on-main: use WorkspaceStore.scheduleReconcileFolder() / reconcileFolderAsync() instead of synchronous reconcileFolder()/refreshFolder() from live UI/coordinator paths.
  7. pbxproj-in-sync: every Swift source file in Spiti/, SpitiTests/, and SpitiUIReviewTests/ must match apps/ios/Spiti.xcodeproj/project.pbxproj.
  8. no-uitextview-sizethatfits: do not call uiView.sizeThatFits(...) inside UITextView UIViewRepresentable.sizeThatFits; use layoutManager.ensureLayout(for:) + layoutManager.usedRect(for:) + height caching.
  9. no-anyview-in-split-tree: do not use AnyView in WorkspaceSplitTreeView.swift; use the concrete recursive SplitNodeView struct.
  10. no-mirror-fullfsync: do not call .sync_all() on recoverable .md mirror files in crates/notes-peer/src/markdown.rs; SQLite WAL + file_projection.pending is authoritative.
  11. no-notesummary-in-sidebar-signature: do not construct NoteSummary(...) in WorkspaceSidebarTree.swift; use NoteSummary.explicitTitle(from:).
  12. no-raw-revisiontick-in-read-or-todos: key TodosView on store.todosRevisionTick instead of store.revisionTick.
  13. neutral-global-accent-color: keep AccentColor.colorset neutral monochrome so native chrome (dropdowns, labels, icons, carets) never inherits saturated blue; every prominent button (.borderedProminent, .glassProminent, *ProminentButtonStyle, role: .confirm) must specify an explicit non-neutral .tint(Color.spitiAccent) / .tint(SpitiPluginTheme.primaryActionTint).
  14. no-hosting-layoutifneeded-in-sizethatfits: do not call .layoutIfNeeded() inside UIViewRepresentable.sizeThatFits in files hosting UIHostingConfiguration cells; synchronous layout re-enters _UIHostingView.layoutSubviews() inside AG::Graph::with_update and aborts in AG::Graph::value_set.
  15. no-manual-md-stripping: do not manually strip `.md` via `.hasSuffix(".md")` + `.dropLast(...)` in Swift; use `LogicalPathCatalog` (backed by Rust `LogicalPathResolver`) so literal `.md` logical paths like `/projects/workout.md` stay intact.
  16. no-readme-special-casing: zero special-casing of folder/root readme files anywhere in Swift, Rust, Kotlin, or tooling.
  17. no-note-lock-mode: note/path lock mode (`isLocked`, `lockedBy`, `locked_by`, `settingLocked`, `canBeUnlocked`, `note-lock-toggle`) was removed as YAGNI; never re-introduce it.
  18. no-hardcoded-property-skips: do not hardcode frontmatter key-name skips (e.g. `if canon == "views"`) in `crates/notes-peer/src/search_index.rs`; parse YAML blocks structurally.
  19. no-new-legacy-compat: Spiti+ has zero backwards compatibility; per-file ceiling ratchet blocks any new `legacy*` / `backward(s)-compat` / `compat-shim` lines in Swift, Rust, or backend code both locally and in CI.
  20. mac-catalyst-typing-perf-guards: keep the `showWritingTools(_:)` `canPerformAction` short-circuit in `SegmentedProseTextView.swift` and `FSEventStreamCreate` in `NotesFolder.swift` (`FolderWatcher`) on Mac Catalyst so typing lag and idle polling loops cannot regress.
  21. no-outer-inspector-on-navigation: in `WorkspaceSplitView.swift`, attach `.inspector(isPresented:)` inside the `NavigationSplitView` `detail:` column or inside `NavigationStack`, never on the outer `Group` or detached `splitDetailContent` (fixes `f387845` and `224b3f1`).
  22. no-frontmatter-filesystem-metadata: filesystem-like note metadata (`created_at`, `created_by`, `Created by`, `updated_at`, `updated_by`) is owned exclusively by Loro (`PeerNote` / `crates/notes-peer/src/history.rs::extract_note_metadata`), never stamped or edited in YAML frontmatter (fixed in `1f5471e`, `d4a7667`).
  23. no-legacy-shims: this codebase is new; do not add or retain LegacyKeys, LegacyNode, legacyShowMaybe, legacyMaybeFolded, or decodeFlexibleBoolIfPresent compatibility shims. Migrate callers to the canonical schema and delete old formats in the same change.
  24. no-legacy-view-concepts: views are ordinary notes at paths (type: view), not "Saved Views" or attached overlays. Do not re-introduce SavedView*, AttachedViewSpec, SavedViewOverlay, attachedViewID, PersonalViewsStore, defaultTodosPath/defaultCalendarPath/defaultContactsPath/defaultViewPaths, or Kind.savedView.
  25. no-adhoc-view-path-normalization: do not add normalizedViewPath or ad-hoc .md-appending path normalization; resolve paths through LogicalPathCatalog / WorkspaceStore.notePath(_:).
  26. toolbar-buttons-use-label: toolbar buttons and menus must use `Label("<Title>", systemImage: ...)` instead of bare `Image(systemName:)` so Mac Catalyst's `>>` toolbar overflow menu never renders blank rows.
  27. no-tracked-bytecode: do not commit Python bytecode (`*.pyc` or `__pycache__`).
  28. no-saved-view-terminology: call them 'View' / 'Views' (ordinary `type: view` notes), never 'Saved View' / 'Saved Views', `SavedQuery*`, or `saved-view-*` across iOS, UI review tests, backend Rust/Swift, DESIGN.md, and repo skills.
  29. no-unequatable-anyview-in-editor: do not use un-Equatable `AnyView` (or un-Equatable plugin footer/block AnyView factories) inside `SegmentedNoteEditor` block/footer rendering paths; wrap dynamic plugin blocks/footers in concrete or `Equatable` views so SwiftUI structural diffing preserves `SelfSizingLinkListCollectionView` and inline-edit focus.
  30. no-extract-linked-paths-in-plugin-views: do not call `MarkdownBlocks.extractLinkedWorkspacePaths` inside plugin view bodies or SwiftUI `body` blocks; use precomputed codec/index metadata instead of re-parsing Markdown on render.
  31. no-uniffi-error-message-field: do not name a variant field `message` in any Rust `#[derive(...uniffi::Error...)]` enum under `crates/`; Kotlin UniFFI collides with `java.lang.Throwable.message` (use `detail: String` instead).
  32. no-scrollview-scaleeffect-zoom: do not build zoomable diagram/media viewers with SwiftUI `.scaleEffect(zoomScale/magnification/pinchScale)` or `.scaleEffect(..., anchor: .topLeading)`; use a viewport camera (`MermaidViewportCamera` in `MermaidFlowchart.swift`) or native `UIScrollView` (`PhotoViews.swift`) inside `.fullScreenCover`.
  33. no-parallel-sort-types: sorting is owned by the standalone `SortSpec` + `ItemSorter` primitive in `apps/ios/Spiti/SortSpec.swift`; do not re-introduce parallel sort enums/structs (`ViewSort`, `ViewSortField`, `ViewSortDirection`, `FolderSortSetting`, `FolderSortField`, `FolderSortDirection`, `FolderSortKey`, `TodoSortOption`) or bridge converters (`todoSortOption(for:)`, `viewSort(for:)`).
  34. no-hardcoded-frontmatter-property-kinds: do not hardcode frontmatter property wrappers (`BuiltInField`, `PersonField`, `WorkspaceCalendarItemKind`, `FilterField.due`/`.assigned`); use `PropertyType` and `PropertyRegistry` (`apps/ios/Spiti/PropertyRegistry.swift`).
  35. no-insert-actions-in-note-overflow: do not add block or embed insertion actions (`Insert Todo View…`, `Insert Kanban Column…`, `Insert Inline View…`, `showsInsert*`, `"note-insert-*"`) to `PathOverflowMenu` / note actions `[...]`; register them as `CommandID` commands in `CommandTarget.swift`, `KeymapStore.swift`, `SpitiCommands.swift`, and the Command Palette.
  36. no-dynamic-properties-menu-label: keep the `PathOverflowMenu` Properties item labeled simply `"Properties"` (never `"Hide Properties"` / `"Show Properties"` and never thread `isPropertiesPresented` into `PathOverflowMenu` in `apps/ios/Spiti/Editor/Path/PathShell.swift`).
  37. no-unconditional-note-sort-section: scope the Path Settings sidebar Sort section to folders via `PathSettingsSectionItem.folderSidebarSortSection(store:sync:target:)` (never resurrect `noteSortSection(` or instantiate `PathSortContentView(` outside `PathAppearanceSheet.swift`).
  38. no-per-group-plugin-enablement: compiled plugins are active app-wide (55eab5cd); never re-introduce per-group "Enable ... in this Group" toggles, `enabledInGroup`, `enabledPluginIDs`, `enabledUIPlugins`, `PluginGroupConfig`, `FfiUnavailableReason`, `PluginDefaultSettingsView`, or `PadSettingsView`.
  39. no-duplicate-nostr-plugin-settings: Nostr relay and signing key settings live exclusively in Settings → Nostr (`apps/ios/Spiti/Settings/AppSettingsSubpages.swift`); never duplicate Nostr fields or read-only Nostr summaries inside plugin Settings views.
  40. no-hardcoded-plugin-ids-in-core: core path, link, and shell files must not hardcode specific plugin IDs or URL schemes; route through SpitiExtensionPoints registries and generic `is_external_url`.
  41. no-published-high-freq-plugin-host: do not mark sidebar accessories, link presentations, noteData*, or editorDecorations* `@Published` on `SpitiExtensionHost`.
  42. no-plugin-env-isolation-leak: do not read test/benchmark environment flags inside `SpitiExtensionHost` or `plugins/`.
  43. swift-file-line-ceiling: Swift files under `apps/ios/Spiti/`, `apps/ios/SpitiExtensionPoints/`, and `plugins/*/ios/Sources/` are capped at 1,000 non-comment code lines; existing monoliths have a per-file ceiling ratchet that blocks further growth so new work extracts cohesive single-owner files.
  44. no-nonstatic-heavy-formatter-or-regex: do not allocate `DateFormatter()`, `ISO8601DateFormatter()`, `NumberFormatter()`, `ByteCountFormatter()`, `DateComponentsFormatter()`, `RelativeDateTimeFormatter()`, `DateIntervalFormatter()`, or `NSRegularExpression(...)` outside `static let`/`static var` initializers (per-file ratchet for remaining cold sites).
  45. no-expensive-work-in-sort-comparator: do not call FFI/path-parsing/date-parsing/formatter/regex work (`parseLogicalPathIdentity`, `logicalPathComparisonKey`, `pathTarget`, `pathCatalog.*`, `WorkspacePath.*`, `parseISODate`, `parseFlexibleDate`, `DateFormatter`, `ISO8601DateFormatter`, `NSRegularExpression`) inside `.sorted {` / `.sort {` comparators; precompute sort keys in O(N) before sorting (Schwartzian transform).
  46. no-nested-linear-scan-in-loop: do not add `.first(where:)`, `.firstIndex(where:)`, or `.contains(where:)` inside `for`/`while`/`.map`/`.compactMap`/`.flatMap`/`.filter`/`.forEach` loops (per-file ratchet for existing sites); index into a `Dictionary` or `Set` before the loop.
  47. no-full-workspace-scan-in-swiftui-body: do not run `store.paths`/`store.entries`/`store.notes`/`store.items` `.map`/`.compactMap`/`.filter`/`.sorted` directly inside `var body: some View`; read precomputed/cached projections from the store or model.
  48. no-linear-shift-or-string-offset-in-loop: do not call `.removeFirst()` or `.index(...startIndex, offsetBy:)` inside `for`/`while`/closure loops (per-file ratchet for existing sites); use index slicing or cursor advancement instead.
  49. no-deleted-code-tombstone-tests: do not add unit/UI tests that assert deleted symbols, removed enum variants, removed verbs/RPC ops, or removed UI menus stay rejected/absent; delete the dead code, verify removal once with search, and test live behavior instead.
  50. no-deleted-omnibar-placement-abstractions: deleted Omnibar, placement, preset, and `.ask` abstractions (`PanePlacement`, `OpenDisposition`, `LauncherURLAction`, `LauncherItem.Kind.urlAction`, `LauncherItem.Kind.create`, `CommandTarget.launcherPreset`, `CommandParameterID.splitSize`, `CommandSemanticType.splitSize`, `ParameterProvenance.typeDynamic`, `CommandStepArgument.ask`, `askParameters`, `tryFocusOtherWindowOwningLayout`, `PaneTargetName`, `PaneCommandTarget`) must not be re-introduced; use `Disposition`, unified command targets, and typed parameter bindings.

Inline exceptions require reason, expiry date, and human approval:
  // guardrail-allow(<rule>): <reason> (expires YYYY-MM-DD, approved: <name>)
"""

from __future__ import annotations

import datetime
import json
import pathlib
import re
import subprocess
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


def iter_ios_swift_files(root: pathlib.Path) -> list[pathlib.Path]:
    """Return all app, plugin-kit, and plugin Swift source files under root."""
    files: list[pathlib.Path] = []
    seen: set[pathlib.Path] = set()
    skip_dirs = {"build", ".build", ".swiftpm", "target", "DerivedData"}
    roots: list[pathlib.Path] = [
        root / "apps" / "ios" / "Spiti",
        root / "apps" / "ios" / "SpitiKit" / "Sources",
        root / "apps" / "ios" / "SpitiExtensionPoints",
    ]
    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for sources_dir in sorted(plugins_dir.rglob("Sources")):
            if not sources_dir.is_dir():
                continue
            rel_parts = sources_dir.relative_to(root).parts
            if any(part in skip_dirs or part == "Tests" for part in rel_parts):
                continue
            roots.append(sources_dir)
    for scan_root in roots:
        if not scan_root.is_dir():
            continue
        for swift_file in sorted(scan_root.rglob("*.swift")):
            rel_parts = swift_file.relative_to(root).parts
            if any(part in skip_dirs for part in rel_parts):
                continue
            resolved = swift_file.resolve()
            if resolved in seen:
                continue
            seen.add(resolved)
            files.append(swift_file)
    return files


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
            re.compile(r"\b(?:BlockNoteEditor|PageOutlineEngine|MarkdownReadView|MarkdownReadBlock|EditorInteractionMode|SavedViewDest|AgentBackend|AgentAuthSigner|AgentSSEParser|AgentChatView|AgentSessionsView|AgentStore|CalendarEventCreation\w*|CalendarWeekView|CalendarTimedColumnView)\b|\"note-outline-mode\"|\"note-properties\"|personal-views\.json"),
            "BlockNoteEditor, Outline Mode, MarkdownReadView/MarkdownReadBlock/EditorInteractionMode (7f539ed, 3ce6df1f), attached views/SavedViewDest/personal-views.json (9c979ff), in-app AgentBackend/AgentChatView/AgentSessionsView/AgentStore (3761ac16), Calendar Week/EventCreation (ef356f23), and the '...' Properties menu item were removed; use SegmentedNoteEditor, file-backed spiti-view notes, Month/Agenda calendar, and the native Properties inspector.",
            lambda p: True,
        ),
        (
            "single-codec-boundary",
            re.compile(r"\bMarkdownBlocks\.parse\b"),
            "Segmented editor views/sessions must not call MarkdownBlocks.parse directly; add or use a helper on SegmentedDocumentCodec (apps/ios/Spiti/Editor/SegmentedDocumentCodec.swift).",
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
        (
            "no-readme-special-casing",
            re.compile(r"readme" + r"\.md" + r"|\b(?:isReadme|rootReadme|forReadmePath|isFolderReadme)\b", re.IGNORECASE),
            "Do not special-case readme files anywhere in Swift; every note path maps 1-to-1 to its logical path.",
            lambda p: True,
        ),
        (
            "no-note-lock-mode",
            re.compile(r"\b(?:isLocked|lockedBy|settingLocked|canBeUnlocked|isPageLocked|isNoteLocked)\b|\"(?:locked_by|locked by|note-lock-toggle|toggle-lock-note|page-settings-lock-toggle|Lock Page|Lock Note)\""),
            "Note/path lock mode was completely removed as YAGNI (2fe95a5); do not re-introduce lock mode properties, guards, or UI.",
            lambda p: True,
        ),
        (
            "no-frontmatter-filesystem-metadata",
            re.compile(
                r"\b(?:settingCreatedAt|createdAtString|formatCreatedAtISO)\b"
                r"|\bcase\s+createdBy\b|\b\.createdBy\b"
                r"|\"created-by-picker\""
                r"|settingProperty\s*\(\s*key:\s*\"(?:created_at|created_by|Created by|created by|updated_at|updated_by|Updated by|updated by)\""
                r"|(?:created_at|Created by|created_by|updated_at|updated_by):\s"
            ),
            "Filesystem-like note metadata (created_at, created_by, updated_at, updated_by) is owned exclusively by Loro (1f5471e, d4a7667); never stamp or edit it in YAML frontmatter. Read PeerNote.createdAtMs / updatedAtMs / createdBy* / updatedBy* from crates/notes-peer/src/history.rs::extract_note_metadata instead.",
            lambda p: True,
        ),
        (
            "no-frontmatter-filesystem-metadata",
            re.compile(r"\"Created by\""),
            "Filesystem-like note metadata (created_at, created_by, updated_at, updated_by) is owned exclusively by Loro (1f5471e, d4a7667); keep the 'Created by' label strictly inside PathMetadata.swift.",
            lambda p: p.name != "PathMetadata.swift",
        ),
        (
            "no-legacy-shims",
            re.compile(r"\b(?:LegacyKeys|LegacyNode|legacyShowMaybe|legacyMaybeFolded|decodeFlexibleBoolIfPresent)\b"),
            "Do not add or keep legacy decode shims in this codebase; migrate callers to the canonical schema in apps/ios/Spiti/ViewModels.swift and delete old formats in the same change.",
            lambda p: True,
        ),
        (
            "no-legacy-view-concepts",
            re.compile(r"(?i)\bsaved[-_ ]?views?\b|\b(?:SavedView\w*|SavedQuery\w*|requires?CanonicalSavedQuery|AttachedViewSpec|SavedViewOverlay|attachedViewID|PersonalViewsStore|defaultTodosPath|defaultCalendarPath|defaultContactsPath|defaultViewPaths)\b|case\s+savedView\b"),
            "Views are ordinary notes at paths (type: view), never 'Saved Views' or attached overlays; use 'View' / 'Views', WorkspaceView, ViewDocument, ViewEvaluator, ViewQuery*, and normal note path routing.",
            lambda p: True,
        ),
        (
            "no-adhoc-view-path-normalization",
            re.compile(r"\bnormalizedViewPath\b"),
            "Do not normalize view paths with ad-hoc .md appending; resolve paths through LogicalPathCatalog or WorkspaceStore.notePath(_:).",
            lambda p: True,
        ),
        (
            "no-parallel-sort-types",
            re.compile(
                r"\b(?:ViewSort|ViewSortField|ViewSortDirection|FolderSortSetting|FolderSortField|FolderSortDirection|FolderSortKey|TodoSortOption)\b"
                r"|\b(?:todoSortOption|viewSort)\s*\(\s*for:"
            ),
            "Sorting is owned by the standalone SortSpec + ItemSorter primitive in apps/ios/Spiti/SortSpec.swift; do not re-introduce parallel sort types (ViewSort, FolderSortSetting, TodoSortOption) or bridge converters.",
            lambda p: True,
        ),
        (
            "no-per-group-plugin-enablement",
            re.compile(
                r"\b(?:enabledInGroup|enabledPluginIDs|enabledUIPlugins|PluginGroupConfig|FfiUnavailableReason|PluginDefaultSettingsView|PadSettingsView)\b"
                r"|Enable\s+(?:[A-Za-z0-9_\\() ]+\s+)?in\s+[Tt]his\s+Group"
            ),
            "Compiled plugins are active app-wide (55eab5cd); do not re-introduce per-group enablement toggles, PluginGroupConfig, FfiUnavailableReason, PluginDefaultSettingsView, or PadSettingsView. Use synced mounts (PluginMountBinding) for workspace paths and return nil from appSettingsEntry(context:) for zero-config plugins.",
            lambda p: True,
        ),
        (
            "no-duplicate-nostr-plugin-settings",
            re.compile(
                r"SpitiLocalStore\.Keys\.(?:nostrRelay|nostrNsec)|Manage your Nostr relay"
            ),
            "Nostr relay and signing key configuration belongs exclusively in Settings → Nostr (apps/ios/Spiti/Settings/AppSettingsSubpages.swift); do not duplicate Nostr fields or read-only Nostr summaries inside plugin Settings views.",
            lambda p: "plugins" in p.parts and "SettingsView" in p.name,
        ),
    ]

    for swift_file in iter_ios_swift_files(root):
        rel = swift_file.relative_to(root)
        lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        for lineno, line in enumerate(lines, start=1):
            code = strip_line_comment(line)
            for rule, regex, guidance, predicate in patterns:
                if not predicate(swift_file):
                    continue
                target = (
                    code
                    if rule
                    in {
                        "no-frontmatter-filesystem-metadata",
                        "no-parallel-sort-types",
                        "no-per-group-plugin-enablement",
                        "no-duplicate-nostr-plugin-settings",
                    }
                    else line
                )
                if regex.search(target):
                    allowed, allow_err = is_allowed(line, rule, today)
                    if allow_err:
                        errors.append(f"{rel}:{lineno}: [{rule}] {allow_err}")
                    elif not allowed:
                        errors.append(f"{rel}:{lineno}: [{rule}] {guidance}")

        # Rule 15: no-manual-md-stripping — catches `.hasSuffix(".md")` paired with `.dropLast(...)`
        # on the same or adjacent line without false-positiving on unrelated `.dropLast(3)` calls.
        if swift_file.name != "WorkspacePath.swift":
            for idx, line in enumerate(lines):
                if ".dropLast(" not in line:
                    continue
                window = "\n".join(lines[max(0, idx - 2) : min(len(lines), idx + 2)])
                if '.hasSuffix(".md")' in window or '.dropLast(".md".count)' in line:
                    allowed, allow_err = is_allowed(line, "no-manual-md-stripping", today)
                    if allow_err:
                        errors.append(f"{rel}:{idx + 1}: [no-manual-md-stripping] {allow_err}")
                    elif not allowed:
                        errors.append(
                            f"{rel}:{idx + 1}: [no-manual-md-stripping] "
                            "Do not manually strip '.md' via .hasSuffix(\".md\") + .dropLast(...); "
                            "use LogicalPathCatalog (backed by Rust LogicalPathResolver) so literal '.md' logical paths like /projects/workout.md stay intact."
                        )

    return errors


def check_pbxproj_sync(root: pathlib.Path) -> list[str]:
    pbxproj = root / "apps" / "ios" / "Spiti.xcodeproj" / "project.pbxproj"
    if not pbxproj.is_file():
        return [f"Missing Xcode project file: {pbxproj}"]

    pbx_text = pbxproj.read_text(encoding="utf-8", errors="replace")
    errors: list[str] = []

    for rel_dir in ("apps/ios/Spiti", "apps/ios/SpitiTests", "apps/ios/SpitiUIReviewTests"):
        directory = root / rel_dir
        if not directory.is_dir():
            continue
        for swift_file in sorted(directory.rglob("*.swift")):
            name = swift_file.name
            rel_path = swift_file.relative_to(root).as_posix()
            if f"/* {name} */" not in pbx_text and f"path = {name};" not in pbx_text:
                errors.append(
                    f"{rel_path}: [pbxproj-in-sync] Swift file is missing from apps/ios/Spiti.xcodeproj/project.pbxproj; run `xcodegen generate --spec apps/ios/project.yml`."
                )

    return errors


def strip_line_comment(line: str) -> str:
    return line.split("//", 1)[0]


def strip_comments_and_strings(line: str) -> str:
    """Strip single-line comments and mask string literals for brace/identifier scanning."""
    code = strip_line_comment(line)
    return re.sub(r'"(?:\\.|[^"\\])*"', '""', code)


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
        for swift_file in iter_ios_swift_files(root):
            rel = swift_file.relative_to(root)
            lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
            always_check = swift_file.name in {
                "SegmentedProseTextView.swift",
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
    split_tree_file = spiti_dir / "Shell/WorkspaceSplitTreeView.swift"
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
    sidebar_tree_file = spiti_dir / "Store/WorkspaceSidebarTree.swift"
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
    todos_file = spiti_dir / "Features/TodosView.swift"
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

    # 14. no-hosting-layoutifneeded-in-sizethatfits
    stf_sig_re = re.compile(r"\bfunc\s+sizeThatFits\b")
    layout_if_needed_re = re.compile(r"\.layoutIfNeeded\s*\(")
    hosting_layout_guidance = (
        "Do not call .layoutIfNeeded() inside UIViewRepresentable.sizeThatFits when the view hosts "
        "UIHostingConfiguration cells; synchronous layout re-enters _UIHostingView.layoutSubviews() "
        "inside AG::Graph::with_update and aborts in AG::Graph::value_set. Return measured/estimated "
        "content height and schedule async invalidateIntrinsicContentSize() from layoutSubviews()."
    )
    if spiti_dir.is_dir():
        for swift_file in iter_ios_swift_files(root):
            text = swift_file.read_text(encoding="utf-8", errors="replace")
            if "UIHostingConfiguration" not in text:
                continue
            rel = swift_file.relative_to(root)
            in_stf = False
            brace_depth = 0
            for lineno, line in enumerate(text.splitlines(), start=1):
                code = strip_line_comment(line)
                if not in_stf and stf_sig_re.search(code):
                    in_stf = True
                    brace_depth = code.count("{") - code.count("}")
                elif in_stf:
                    brace_depth += code.count("{") - code.count("}")
                    if brace_depth <= 0:
                        in_stf = False
                if in_stf and layout_if_needed_re.search(code):
                    check_line_rule(
                        rel,
                        lineno,
                        line,
                        "no-hosting-layoutifneeded-in-sizethatfits",
                        hosting_layout_guidance,
                        today,
                        errors,
                    )

    # 20. mac-catalyst-typing-perf-guards
    prose_tv = spiti_dir / "Editor/Prose/SegmentedProseTextView.swift"
    if prose_tv.is_file():
        prose_code = "\n".join(
            strip_line_comment(l)
            for l in prose_tv.read_text(encoding="utf-8", errors="replace").splitlines()
        )
        if "showWritingTools" not in prose_code or "canPerformAction" not in prose_code:
            errors.append(
                "apps/ios/Spiti/Editor/Prose/SegmentedProseTextView.swift: [mac-catalyst-typing-perf-guards] "
                "Missing canPerformAction(_:withSender:) short-circuit for UIResponder.showWritingTools(_:); "
                "without it AppKit Writing Tools walks the responder chain on every Mac Catalyst keystroke (~47% Main Thread)."
            )

    notes_folder = root / "apps" / "ios" / "SpitiKit" / "Sources" / "SpitiCore" / "Models" / "NotesFolder.swift"
    if notes_folder.is_file():
        folder_code = "\n".join(
            strip_line_comment(l)
            for l in notes_folder.read_text(encoding="utf-8", errors="replace").splitlines()
        )
        if "FSEventStreamCreate" not in folder_code:
            errors.append(
                "apps/ios/SpitiKit/Sources/SpitiCore/Models/NotesFolder.swift: [mac-catalyst-typing-perf-guards] "
                "FolderWatcher must use CoreServices FSEventStreamCreate on Mac Catalyst (#if targetEnvironment(macCatalyst)) "
                "instead of DispatchSource/polling fallback loops (f4c7f64)."
            )

    # 29. no-unequatable-anyview-in-editor
    errors.extend(_check_unequatable_anyview_in_editor(root, today))

    # 30. no-extract-linked-paths-in-plugin-views
    errors.extend(_check_extract_linked_paths_in_plugin_views(root, today))

    return errors


def _check_unequatable_anyview_in_editor(root: pathlib.Path, today: datetime.date) -> list[str]:
    errors: list[str] = []
    spiti_dir = root / "apps" / "ios" / "Spiti"
    type_decl_re = re.compile(r"\b(?:struct|class|enum|extension)\s+([A-Za-z_]\w*)\b")
    anyview_re = re.compile(r"\bAnyView\b")
    plugin_editor_anyview_call_re = re.compile(
        r"\bpluginHost\s*\.\s*(?:makeNoteFooter\w*|noteFooter\w*|makeFooter\w*|makeEditorBlock\w*|makeBlock\w*|footerView\w*|blockView\w*)\s*\("
    )
    guidance = (
        "Do not render un-Equatable AnyView inside SegmentedNoteEditor block/footer paths; "
        "type-erased views defeat SwiftUI structural diffing and tear down SelfSizingLinkListCollectionView "
        "during prose typing. Wrap plugin block/footer views in a concrete Equatable SwiftUI view or EquatableView."
    )

    def scan_file(path: pathlib.Path, require_block_or_footer_type: bool) -> None:
        if not path.is_file():
            return
        rel = path.relative_to(root)
        raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        brace_depth = 0
        pending_header: str | None = None
        pending_type_name: str | None = None
        # Stack of (body_entry_depth, type_name, is_equatable)
        type_stack: list[tuple[int, str, bool]] = []

        for lineno, raw in enumerate(raw_lines, start=1):
            masked = strip_comments_and_strings(raw)
            code = strip_line_comment(raw)

            if pending_header is None:
                m = type_decl_re.search(masked)
                if m:
                    pending_header = masked[m.start() :]
                    pending_type_name = m.group(1)
            else:
                pending_header += " " + masked

            prev_depth = brace_depth
            brace_depth += masked.count("{") - masked.count("}")

            if pending_header is not None and "{" in masked:
                header_part = pending_header.split("{", 1)[0]
                is_equatable = bool(re.search(r"\bEquatable\b", header_part))
                # Entry depth is the depth right after the opening '{' of this type declaration.
                open_delta = masked.split("{", 1)[0].count("{") - masked.split("{", 1)[0].count("}") + 1
                entry_depth = prev_depth + open_delta
                type_stack.append((entry_depth, pending_type_name or "", is_equatable))
                pending_header = None
                pending_type_name = None

            active_type = type_stack[-1] if type_stack else None
            in_equatable_type = active_type is not None and active_type[2]
            active_name = active_type[1] if active_type else ""
            in_target_type = (
                not require_block_or_footer_type
                or bool(re.search(r"(?:Block|Footer).*View$", active_name))
            )

            if in_target_type and not in_equatable_type:
                has_equatable_wrapper = (
                    "EquatableView(" in code
                    or ".equatable()" in code
                )
                if anyview_re.search(code) and not has_equatable_wrapper:
                    check_line_rule(
                        rel,
                        lineno,
                        raw,
                        "no-unequatable-anyview-in-editor",
                        guidance,
                        today,
                        errors,
                    )
                elif not require_block_or_footer_type and plugin_editor_anyview_call_re.search(code) and not has_equatable_wrapper:
                    check_line_rule(
                        rel,
                        lineno,
                        raw,
                        "no-unequatable-anyview-in-editor",
                        guidance,
                        today,
                        errors,
                    )

            while type_stack and brace_depth < type_stack[-1][0]:
                type_stack.pop()

    scan_file(spiti_dir / "Editor/SegmentedNoteEditor.swift", require_block_or_footer_type=False)
    plugins_dir = spiti_dir / "Plugins"
    if plugins_dir.is_dir():
        for plugin_swift in sorted(plugins_dir.rglob("*.swift")):
            scan_file(plugin_swift, require_block_or_footer_type=True)

    return errors


def _check_extract_linked_paths_in_plugin_views(root: pathlib.Path, today: datetime.date) -> list[str]:
    errors: list[str] = []
    extract_re = re.compile(r"\bMarkdownBlocks\s*\.\s*extractLinkedWorkspacePaths\b")
    view_body_start_re = re.compile(r"\bvar\s+body\s*:\s*some\s+View\b|@ViewBuilder\b|->\s*some\s+View\b")
    guidance = (
        "Do not call MarkdownBlocks.extractLinkedWorkspacePaths inside plugin view bodies or SwiftUI View body "
        "rendering; pass precomputed link targets or cached metadata instead of re-parsing Markdown on render."
    )

    for swift_file in iter_ios_swift_files(root):
        rel = swift_file.relative_to(root)
        rel_str = rel.as_posix()
        is_plugin_file = (
            rel_str.startswith(("apps/ios/Spiti/Extensions/", "apps/ios/SpitiExtensionPoints/", "plugins/"))
            or "Plugin" in swift_file.name
        )
        raw_lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()

        in_view_body = False
        pending_view_sig = False
        body_depth = 0
        for lineno, raw in enumerate(raw_lines, start=1):
            masked = strip_comments_and_strings(raw)
            code = strip_line_comment(raw)

            if not in_view_body:
                if view_body_start_re.search(masked):
                    if "{" in masked:
                        in_view_body = True
                        body_depth = masked.count("{") - masked.count("}")
                    else:
                        pending_view_sig = True
                elif pending_view_sig and "{" in masked:
                    in_view_body = True
                    pending_view_sig = False
                    body_depth = masked.count("{") - masked.count("}")
            else:
                body_depth += masked.count("{") - masked.count("}")

            if (is_plugin_file or in_view_body) and extract_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    raw,
                    "no-extract-linked-paths-in-plugin-views",
                    guidance,
                    today,
                    errors,
                )

            if in_view_body and body_depth <= 0:
                in_view_body = False

    return errors


def _parse_asset_component(raw: object) -> float | None:
    if isinstance(raw, (int, float)):
        val = float(raw)
        return val / 255.0 if val > 1.0 else val
    if not isinstance(raw, str):
        return None
    s = raw.strip()
    try:
        if s.lower().startswith("0x"):
            return int(s, 16) / 255.0
        val = float(s)
        return val / 255.0 if val > 1.0 else val
    except ValueError:
        return None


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
                color_obj = entry.get("color", {})
                if "reference" in color_obj:
                    errors.append(
                        f"{rel}: [neutral-global-accent-color] color entry #{idx} uses system reference "
                        f"'{color_obj['reference']}'; keep global AccentColor explicit neutral monochrome."
                    )
                    continue
                comps = color_obj.get("components", {})
                rgb = [_parse_asset_component(comps.get(ch)) for ch in ("red", "green", "blue")]
                if any(v is None for v in rgb):
                    errors.append(
                        f"{rel}: [neutral-global-accent-color] color entry #{idx} has unparseable RGB components: {comps}"
                    )
                    continue
                rgb_vals = [v for v in rgb if v is not None]
                if max(rgb_vals) - min(rgb_vals) > 0.05:
                    errors.append(
                        f"{rel}: [neutral-global-accent-color] color entry #{idx} is saturated "
                        f"(rgb={[round(v, 3) for v in rgb_vals]}); keep global AccentColor neutral monochrome "
                        "so native dropdowns, icons, labels, and carets never inherit blue/accent tint. "
                        "Use Color.spitiAccent explicitly on primary action buttons (e.g. Save, Retry)."
                    )

    theme_files = [
        root / "apps" / "ios" / "SpitiKit" / "Sources" / "SpitiDesignSystem" / "Theme" / "SpitiTheme.swift",
        root / "apps" / "ios" / "SpitiExtensionPoints" / "Sources" / "SpitiExtensionPoints" / "ExtensionTheme.swift",
    ]
    for theme_file in theme_files:
        if not theme_file.is_file():
            continue
        rel = theme_file.relative_to(root)
        theme_code = "\n".join(
            strip_line_comment(l)
            for l in theme_file.read_text(encoding="utf-8", errors="replace").splitlines()
        )
        if re.search(r"\.(?:systemBlue|blue)\b|\bColor\.blue\b|\bUIColor\.systemBlue\b", theme_code):
            errors.append(
                f"{rel}: [neutral-global-accent-color] blue color detected in {theme_file.name}; "
                "use Hearth Terracotta for Color.spitiAccent / SpitiPluginTheme.primaryActionTint."
            )
        for m in re.finditer(
            r"red:\s*([0-9.]+)\s*,\s*green:\s*([0-9.]+)\s*,\s*blue:\s*([0-9.]+)",
            theme_code,
        ):
            r_val, _, b_val = float(m.group(1)), float(m.group(2)), float(m.group(3))
            if b_val > r_val + 0.15:
                errors.append(
                    f"{rel}: [neutral-global-accent-color] blue RGB literal ({m.group(0)}) detected in "
                    f"{theme_file.name}; use Hearth Terracotta for Color.spitiAccent / SpitiPluginTheme.primaryActionTint."
                )

    spiti_dir = root / "apps" / "ios" / "Spiti"
    today = datetime.date.today()
    accent_tint_re = re.compile(
        r"\.tint\(\s*(?:Color\.spitiAccent|\.spitiAccent|HighContrastTint\.\w+)\s*\)"
    )
    blue_literal_re = re.compile(
        r"(?:\.tint\(\s*(?:[^)]*\.)?blue\b|SettingsIconBadge\([^)]*color:\s*(?:[^,)]*\.)?blue\b|\bColor\.blue\b|\bUIColor\.systemBlue\b|\.systemBlue\b)"
    )
    prominent_button_re = re.compile(
        r"\.buttonStyle\(\s*(?:\.\w*Prominent\b|\w*ProminentButtonStyle\s*\()|\bButton\b[^\n]*\brole\s*:\s*\.confirm\b"
    )
    neutral_tint_re = re.compile(
        r"\.tint\(\s*(?:Color)?\.(?:white|primary|accentColor)\s*\)"
    )
    for swift_file in iter_ios_swift_files(root):
        rel = swift_file.relative_to(root)
        raw_lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        code_lines = [strip_line_comment(l) for l in raw_lines]
        toggle_indent: int | None = None
        for idx, (raw, code) in enumerate(zip(raw_lines, code_lines)):
            lineno = idx + 1
            stripped = code.strip()
            indent = len(code) - len(code.lstrip(" "))

            # Track Toggle(...) modifier chains regardless of modifier ordering
            if re.match(r"^(?:return\s+)?Toggle\b", stripped):
                toggle_indent = indent
            elif toggle_indent is not None:
                if stripped and not stripped.startswith(".") and not stripped.startswith("}") and indent <= toggle_indent:
                    toggle_indent = None
            if toggle_indent is not None and accent_tint_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    raw,
                    "neutral-global-accent-color",
                    "Do not apply accent .tint(...) to Toggle switches; reserve Color.spitiAccent for primary action buttons.",
                    today,
                    errors,
                )

            # Every prominent button style (.borderedProminent, .glassProminent, *ProminentButtonStyle)
            # or role: .confirm button must carry an explicit non-neutral .tint(...) so Dark Mode
            # neutral AccentColor (#E5E5EA/#FFFFFF) never produces white-on-white CTAs.
            prominent_match = prominent_button_re.search(code)
            if prominent_match:
                chain_lines: list[str] = [code]
                for back in range(idx - 1, max(-1, idx - 4), -1):
                    prev_stripped = code_lines[back].strip()
                    if not prev_stripped:
                        continue
                    if prev_stripped.startswith("."):
                        chain_lines.append(code_lines[back])
                    else:
                        break
                for fwd in range(idx + 1, min(len(code_lines), idx + 5)):
                    fwd_stripped = code_lines[fwd].strip()
                    if re.match(r"^(?:Button|Toggle|NavigationLink|Menu|Link)\b", fwd_stripped):
                        break
                    chain_lines.append(code_lines[fwd])
                window = "\n".join(chain_lines)
                is_plugin = str(rel).startswith(("plugins/", "apps/ios/SpitiExtensionPoints/"))
                tint_hint = (
                    ".tint(ExtensionTheme.primaryActionTint) (SpitiExtensionPoints/Sources/SpitiExtensionPoints/ExtensionTheme.swift)"
                    if is_plugin
                    else ".tint(Color.spitiAccent) (apps/ios/Spiti/SpitiTheme.swift)"
                )
                if ".tint(" not in window or neutral_tint_re.search(window):
                    check_line_rule(
                        rel,
                        lineno,
                        raw,
                        "neutral-global-accent-color",
                        f"Prominent button ({prominent_match.group(0).strip()}) must specify an explicit non-neutral {tint_hint} because global AccentColor is neutral monochrome (#E5E5EA/#FFFFFF in Dark Mode).",
                        today,
                        errors,
                    )

            # Disallow hardcoded .blue / .systemBlue in UI chrome (code syntax highlighting excluded)
            if swift_file.name != "CodeSyntaxHighlighter.swift" and blue_literal_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    raw,
                    "neutral-global-accent-color",
                    "Do not use hardcoded .blue/.systemBlue in UI chrome; use neutral semantic colors or Color.spitiAccent for primary CTAs.",
                    today,
                    errors,
                )

    return errors


def check_architecture_guardrails(root: pathlib.Path) -> list[str]:
    """Enforce /correct architectural ratchets across Rust and Swift."""
    today = datetime.date.today()
    errors: list[str] = []

    # Rule 17 (Rust): no-note-lock-mode in crates/notes-peer/src/ and plugins/*/rust/src/ (code only, comments stripped)
    rust_lock_re = re.compile(
        r"\"(?:locked_by|locked by)\"|\bhas_frontmatter_lock\b|\b(?:canon(?:\.as_str\(\))?|canonical_property_key\([^)]*\))\s*==\s*\"lock\""
    )
    rust_lock_roots: list[pathlib.Path] = [root / "crates" / "notes-peer" / "src"]
    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        rust_lock_roots.extend(sorted(p for p in plugins_dir.glob("*/rust/src") if p.is_dir()))
    for rust_src in rust_lock_roots:
        if rust_src.is_dir():
            for rs_file in sorted(rust_src.rglob("*.rs")):
                rel = rs_file.relative_to(root)
                for lineno, raw in enumerate(rs_file.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
                    code = strip_line_comment(raw)
                    if rust_lock_re.search(code):
                        check_line_rule(
                            rel,
                            lineno,
                            raw,
                            "no-note-lock-mode",
                            "Note/path lock mode was completely removed as YAGNI (2fe95a5); do not hardcode or re-introduce lock keys.",
                            today,
                            errors,
                        )

    # Rule 18: no-hardcoded-property-skips inside extract_metadata() in crates/notes-peer/src/search_index.rs
    search_index = root / "crates" / "notes-peer" / "src" / "search_index.rs"
    if search_index.is_file():
        rel = search_index.relative_to(root)
        raw_lines = search_index.read_text(encoding="utf-8", errors="replace").splitlines()
        key_cond_re = re.compile(
            r"\bif\s+(?:matches!\s*\(\s*(?:canon(?:\.as_str\(\))?|canonical_property_key\([^)]*\)|k(?:\.as_str\(\))?)|(?:canon(?:\.as_str\(\))?|canonical_property_key\([^)]*\))\s*==\s*\"|k\.eq_ignore_ascii_case\s*\()"
        )
        in_extract_metadata = False
        for idx, raw in enumerate(raw_lines):
            code = strip_line_comment(raw)
            if code.startswith("fn extract_metadata("):
                in_extract_metadata = True
                continue
            if in_extract_metadata and code == "}":
                in_extract_metadata = False
                continue
            if not in_extract_metadata:
                continue
            if key_cond_re.search(code):
                window = "\n".join(strip_line_comment(l) for l in raw_lines[idx : min(len(raw_lines), idx + 4)])
                if re.search(r"\bcontinue\s*;", window):
                    check_line_rule(
                        rel,
                        idx + 1,
                        raw,
                        "no-hardcoded-property-skips",
                        "Do not hardcode frontmatter key-name skips in search_index.rs; handle multi-line YAML blocks structurally so all scalar properties index uniformly.",
                        today,
                        errors,
                    )

    # Rule 19: no-new-legacy-compat — per-file ceiling ratchet across Swift, Rust, plugins, and backend.
    # Ceiling counts may only decrease (delete legacy shims on sight; never add new ones).
    legacy_re = re.compile(r"\blegacy[a-z0-9_]*|backward[s]?[-_ ]?compat|compat[-_ ]?shim", re.IGNORECASE)
    legacy_ceilings: dict[str, int] = {
        "apps/ios/Spiti/Store/DevicePairingCoordinator.swift": 3,
        "apps/ios/SpitiKit/Sources/SpitiCore/Models/GroupRegistry.swift": 0,
        "apps/ios/Spiti/App/SpitiApp.swift": 0,
        "apps/ios/SpitiKit/Sources/SpitiCore/Models/UserProfile.swift": 3,
        "apps/ios/Spiti/Store/WorkspacePool.swift": 0,
        "crates/notes-peer/src/history.rs": 4,
        "crates/notes-peer/src/pairing.rs": 3,
        "crates/notes-peer/tests/groups.rs": 7,
        "crates/notes-peer/tests/history.rs": 6,
        "crates/notes-peer/tests/unseen_metadata.rs": 3,
    }
    skip_dirs = {"build", ".build", "target", ".gradle", ".swiftpm", "node_modules", ".git"}
    source_exts = {".swift", ".rs", ".c", ".h", ".m", ".mm"}
    seen_files: set[str] = set()
    for rel_root in ("apps/ios/Spiti", "apps/ios/SpitiKit/Sources", "apps/ios/SpitiExtensionPoints", "crates", "apps/backend", "plugins"):
        scan_root = root / rel_root
        if not scan_root.is_dir():
            continue
        for src_file in sorted(scan_root.rglob("*")):
            if not src_file.is_file() or src_file.suffix.lower() not in source_exts:
                continue
            rel_str = src_file.relative_to(root).as_posix()
            if any(part in skip_dirs for part in pathlib.PurePosixPath(rel_str).parts):
                continue
            seen_files.add(rel_str)
            hits: list[tuple[int, str]] = []
            for lineno, line in enumerate(src_file.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
                if legacy_re.search(line):
                    allowed, allow_err = is_allowed(line, "no-new-legacy-compat", today)
                    if allow_err:
                        errors.append(f"{rel_str}:{lineno}: [no-new-legacy-compat] {allow_err}")
                    elif not allowed:
                        hits.append((lineno, line.strip()))
            ceiling = legacy_ceilings.get(rel_str, 0)
            if len(hits) > ceiling:
                sample_line = hits[-1][0]
                errors.append(
                    f"{rel_str}:{sample_line}: [no-new-legacy-compat] "
                    f"Found {len(hits)} legacy/backwards-compat reference(s) (ceiling {ceiling}). "
                    "Spiti+ has ZERO backwards compatibility — migrate callers to the canonical representation and delete legacy shims instead of adding compat code."
                )
            elif len(hits) < ceiling:
                errors.append(
                    f"{rel_str}: [no-new-legacy-compat] "
                    f"Ratchet slack: lower ceiling for {rel_str} from {ceiling} to {len(hits)}"
                )
    if (root / "crates").is_dir():
        for rel_str, ceiling in sorted(legacy_ceilings.items()):
            if rel_str not in seen_files:
                errors.append(
                    f"{rel_str}: [no-new-legacy-compat] "
                    f"Ratchet slack: lower ceiling for {rel_str} from {ceiling} to 0"
                )

    # Rule 21: no-outer-inspector-on-navigation in WorkspaceSplitView.swift
    # In `var body: some View`, `.inspector(isPresented:)` may only appear inside `NavigationSplitView`'s
    # `detail: { ... }` block (never on the outer Group wrapping NavigationSplitView [f387845] and never
    # on `splitDetailContent` in the sidebar-free `else` branch outside NavigationStack [224b3f1]).
    split_view_file = root / "apps" / "ios" / "Spiti" / "Shell" / "WorkspaceSplitView.swift"
    if split_view_file.is_file():
        rel = split_view_file.relative_to(root)
        raw_lines = split_view_file.read_text(encoding="utf-8", errors="replace").splitlines()
        in_body = False
        body_depth = 0
        detail_depth: int | None = None
        for lineno, raw in enumerate(raw_lines, start=1):
            code = strip_line_comment(raw)
            if not in_body and re.search(r"\bvar\s+body\s*:\s*some\s+View\b", code):
                in_body = True
                body_depth = code.count("{") - code.count("}")
                continue
            if not in_body:
                continue
            if detail_depth is None and re.search(r"\bdetail\s*:\s*\{", code):
                before_detail_open = code.split("detail", 1)[0]
                detail_depth = body_depth + before_detail_open.count("{") - before_detail_open.count("}")
            if ".inspector(" in code and detail_depth is None:
                check_line_rule(
                    rel,
                    lineno,
                    raw,
                    "no-outer-inspector-on-navigation",
                    "Do not attach .inspector(isPresented:) outside NavigationSplitView's detail: column or outside NavigationStack in WorkspaceSplitView.swift; outer inspectors break Mac Catalyst sidebarTrackingSeparator and detached-window toolbars (f387845, 224b3f1).",
                    today,
                    errors,
                )
            body_depth += code.count("{") - code.count("}")
            if detail_depth is not None and body_depth <= detail_depth:
                detail_depth = None
            if body_depth <= 0:
                in_body = False

    # Rule 26: toolbar-buttons-use-label across apps/ios/Spiti, SpitiExtensionPoints, and plugins/*/ios/Sources
    # SwiftUI toolbar buttons/menus with bare Image(systemName:) leave NSToolbarItem.label empty,
    # rendering blank rows in Mac Catalyst's `>>` toolbar overflow menu.
    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        in_scope = False
        scope_depth = 0
        label_icon_depth: int | None = None
        for lineno, raw in enumerate(raw_lines, start=1):
            code = strip_line_comment(raw)
            if not in_scope and (
                (".toolbar" in code and "{" in code)
                or re.search(r"\bfunc\s+editingToolbarControls\b", code)
            ):
                in_scope = True
                scope_depth = code.count("{") - code.count("}")
                label_icon_depth = None
                continue
            if not in_scope:
                continue
            if label_icon_depth is None and re.search(r"\bicon\s*:\s*\{", code):
                before_icon = code.split("icon", 1)[0]
                label_icon_depth = scope_depth + before_icon.count("{") - before_icon.count("}")
            if "Image(systemName:" in code and not re.search(r"\bLabel\s*\(", code) and label_icon_depth is None:
                check_line_rule(
                    rel,
                    lineno,
                    raw,
                    "toolbar-buttons-use-label",
                    "Use Label(\"<Title>\", systemImage: ...) instead of bare Image(systemName:) inside SwiftUI .toolbar controls; bare icons produce blank rows in Mac Catalyst's >> toolbar overflow menu.",
                    today,
                    errors,
                )
            scope_depth += code.count("{") - code.count("}")
            if label_icon_depth is not None and scope_depth <= label_icon_depth:
                label_icon_depth = None
            if scope_depth <= 0:
                in_scope = False

    return errors


def check_no_tracked_bytecode(root: pathlib.Path) -> list[str]:
    """Rule 27: fail if git tracks any *.pyc or __pycache__ files."""
    if not (root / ".git").exists():
        return []
    result = subprocess.run(
        ["git", "-C", str(root), "ls-files", "*.pyc", "*__pycache__*"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return []
    tracked = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    return [
        f"{path}: [no-tracked-bytecode] Remove tracked Python bytecode (`git rm --cached {path}`); __pycache__/ and *.pyc belong in .gitignore."
        for path in tracked
    ]


def check_no_saved_view_terminology(root: pathlib.Path) -> list[str]:
    """Rule 28: Views are called 'View' / 'Views', never 'Saved View' / 'Saved Views'."""
    pattern = re.compile(r"(?i)\bsaved[-_ ]?views?\b|\bSavedQuery\w*\b|\brequires?CanonicalSavedQuery\b")
    candidates: list[pathlib.Path] = []
    for single in (
        root / "apps" / "ios" / "DESIGN.md",
    ):
        if single.is_file():
            candidates.append(single)
    for rel_dir, glob in (
        ("apps/ios/SpitiUIReviewTests", "*.swift"),
        ("apps/backend/src", "*.rs"),
        ("crates/spiti-host/src", "*.rs"),
        (".agents/skills", "*.md"),
    ):
        base = root / rel_dir
        if base.is_dir():
            candidates.extend(sorted(base.rglob(glob)))

    errors: list[str] = []
    for path in candidates:
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            if pattern.search(line):
                errors.append(
                    f"{rel}:{lineno}: [no-saved-view-terminology] "
                    "Call them 'View' / 'Views' (not 'Saved View' / 'Saved Views' or 'SavedQuery*'); "
                    "views are ordinary type: view notes."
                )
    return errors


def check_no_duplicate_workspace_link_routing(root: pathlib.Path) -> list[str]:
    """Rule 29: route all UI workspace link opening through WorkspaceNavigator.openWorkspaceLink."""
    allowed = {"WorkspaceNavigator.swift", "WorkspacePath.swift"}
    pattern = re.compile(r"\.resolveWorkspaceLink\(")
    today = datetime.date.today()
    errors: list[str] = []
    for path in iter_ios_swift_files(root):
        if path.name in allowed:
            continue
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = strip_line_comment(line)
            if pattern.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-duplicate-workspace-link-routing",
                    "Do not call resolveWorkspaceLink directly in UI views; route link opening through "
                    "`WorkspaceNavigator.openWorkspaceLink(...)` in apps/ios/Spiti/Shell/WorkspaceNavigator.swift.",
                    today,
                    errors,
                )
    return errors


def check_no_uniffi_error_message_field(root: pathlib.Path) -> list[str]:
    """Rule 31: forbid `message:` fields in #[derive(...uniffi::Error...)] enums (Kotlin Throwable collision)."""
    crates_dir = root / "crates"
    if not crates_dir.is_dir():
        return []
    derive_re = re.compile(r"#\[derive\([^\]]*uniffi::Error[^\]]*\)\]")
    enum_re = re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?enum\s+(\w+)")
    message_field_re = re.compile(r"\bmessage\s*:")
    today = datetime.date.today()
    errors: list[str] = []

    for path in sorted(crates_dir.rglob("*.rs")):
        rel = path.relative_to(root)
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        saw_uniffi_error = False
        in_error_enum = False
        enum_name = ""
        brace_depth = 0

        for lineno, line in enumerate(lines, start=1):
            code = line.split("//", 1)[0]
            if not in_error_enum:
                if derive_re.search(code):
                    saw_uniffi_error = True
                    continue
                if saw_uniffi_error:
                    stripped = code.strip()
                    if not stripped or stripped.startswith("#["):
                        continue
                    m = enum_re.match(code)
                    if m:
                        in_error_enum = True
                        enum_name = m.group(1)
                        brace_depth = code.count("{") - code.count("}")
                        if brace_depth <= 0 and "{" in code:
                            in_error_enum = False
                    saw_uniffi_error = False
                continue

            brace_depth += code.count("{") - code.count("}")
            if message_field_re.search(code):
                allowed, allow_err = is_allowed(line, "no-uniffi-error-message-field", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-uniffi-error-message-field] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-uniffi-error-message-field] "
                        f"Do not name a field 'message' in #[derive(uniffi::Error)] enum {enum_name}; "
                        "Kotlin UniFFI collides with java.lang.Throwable.message. Use 'detail: String' instead."
                    )
            if brace_depth <= 0:
                in_error_enum = False

    return errors


def check_no_scrollview_scaleeffect_zoom(root: pathlib.Path) -> list[str]:
    """Rule 32: forbid zoomable viewers built with SwiftUI .scaleEffect(zoomScale/anchor: .topLeading)."""
    zoom_scale_re = re.compile(
        r"\.scaleEffect\([^)]*(?:\b(?:zoomScale|magnification|pinchScale|currentScale)\b|anchor:\s*\.topLeading)"
    )
    today = datetime.date.today()
    errors: list[str] = []

    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = line.split("//", 1)[0]
            if zoom_scale_re.search(code):
                allowed, allow_err = is_allowed(line, "no-scrollview-scaleeffect-zoom", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-scrollview-scaleeffect-zoom] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-scrollview-scaleeffect-zoom] "
                        "Do not build zoomable viewers with SwiftUI .scaleEffect(...) inside a ScrollView; "
                        "use MermaidViewportCamera (apps/ios/SpitiKit/Sources/SpitiMarkdown/Mermaid/MermaidFlowchart.swift) or UIScrollView "
                        "(apps/ios/Spiti/Editor/Media/PhotoViews.swift) inside .fullScreenCover."
                    )
    return errors


def check_no_hardcoded_frontmatter_property_kinds(root: pathlib.Path) -> list[str]:
    """Rule 34: forbid hardcoded frontmatter property wrappers (BuiltInField, PersonField, FilterField.due/assigned/dateRange)."""
    forbidden_re = re.compile(
        r"\b(?:enum\s+BuiltInField|enum\s+PersonField|enum\s+WorkspaceCalendarItemKind|case\s+assigned\b|case\s+due\b|ViewAssigneeToken\.unassigned)\b"
    )
    today = datetime.date.today()
    errors: list[str] = []

    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = line.split("//", 1)[0]
            if forbidden_re.search(code):
                allowed, allow_err = is_allowed(line, "no-hardcoded-frontmatter-property-kinds", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-hardcoded-frontmatter-property-kinds] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-hardcoded-frontmatter-property-kinds] "
                        "Do not hardcode frontmatter property names or dedicated BuiltInField/PersonField/FilterField.due/assigned wrappers; "
                        "use PropertyType and PropertyRegistry (apps/ios/Spiti/PropertyRegistry.swift)."
                    )
    return errors


def check_no_insert_actions_in_note_overflow(root: pathlib.Path) -> list[str]:
    """Rule 35: forbid block/embed insertion actions in PathOverflowMenu / note actions [...]."""
    direct_re = re.compile(
        r"\bshowsInsert[A-Z]\w*\b"
        r"|\bonInsert(?:InlineView|KanbanColumn|TodoView|Block|View|Embed)\w*\b"
        r"|\"note-insert-[a-z0-9-]+\""
    )
    overflow_label_re = re.compile(r"Label\(\s*\"Insert\b")
    guidance = (
        "Do not add block or embed insertion actions to PathOverflowMenu / note actions [...]; "
        "register them as CommandID commands in apps/ios/Spiti/Commands/CommandTarget.swift, KeymapStore.swift, "
        "SpitiCommands.swift, and the Command Palette in WorkspaceViews.swift instead."
    )
    today = datetime.date.today()
    errors: list[str] = []

    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        in_overflow_args = False
        awaiting_overflow_body = False
        in_overflow_body = False
        paren_depth = 0
        brace_depth = 0

        for lineno, line in enumerate(lines, start=1):
            code = strip_line_comment(line)
            masked = strip_comments_and_strings(line)
            matched = False

            if direct_re.search(code):
                check_line_rule(
                    rel, lineno, line, "no-insert-actions-in-note-overflow", guidance, today, errors
                )
                matched = True

            if not in_overflow_args and not awaiting_overflow_body and not in_overflow_body:
                idx = masked.find("PathOverflowMenu(")
                if idx != -1:
                    tail = masked[idx + len("PathOverflowMenu") :]
                    in_overflow_args = True
                    paren_depth = 0
                    for pos, ch in enumerate(tail):
                        if ch == "(":
                            paren_depth += 1
                        elif ch == ")":
                            paren_depth -= 1
                            if paren_depth == 0:
                                in_overflow_args = False
                                rest = tail[pos + 1 :]
                                if "{" in rest:
                                    in_overflow_body = True
                                    brace_depth = rest.count("{") - rest.count("}")
                                    if brace_depth <= 0:
                                        in_overflow_body = False
                                else:
                                    awaiting_overflow_body = True
                                break
            elif in_overflow_args:
                for pos, ch in enumerate(masked):
                    if ch == "(":
                        paren_depth += 1
                    elif ch == ")":
                        paren_depth -= 1
                        if paren_depth == 0:
                            in_overflow_args = False
                            rest = masked[pos + 1 :]
                            if "{" in rest:
                                in_overflow_body = True
                                brace_depth = rest.count("{") - rest.count("}")
                                if brace_depth <= 0:
                                    in_overflow_body = False
                            else:
                                awaiting_overflow_body = True
                            break
            elif awaiting_overflow_body:
                stripped = masked.strip()
                if stripped.startswith("{"):
                    awaiting_overflow_body = False
                    in_overflow_body = True
                    brace_depth = masked.count("{") - masked.count("}")
                    if brace_depth <= 0:
                        in_overflow_body = False
                elif stripped:
                    awaiting_overflow_body = False
            elif in_overflow_body:
                if not matched and overflow_label_re.search(code):
                    check_line_rule(
                        rel, lineno, line, "no-insert-actions-in-note-overflow", guidance, today, errors
                    )
                brace_depth += masked.count("{") - masked.count("}")
                if brace_depth <= 0:
                    in_overflow_body = False

            if path.name == "PathShell.swift" and not matched and overflow_label_re.search(code):
                check_line_rule(
                    rel, lineno, line, "no-insert-actions-in-note-overflow", guidance, today, errors
                )

    return errors


def check_no_dynamic_properties_menu_label(root: pathlib.Path) -> list[str]:
    """Rule 36: keep PathOverflowMenu's Properties item labeled simply 'Properties'."""
    hide_re = re.compile(r"\"Hide Properties\"")
    shell_re = re.compile(r"\"(?:Hide|Show) Properties\"|\bisPropertiesPresented\b")
    guidance = (
        "Always label the PathOverflowMenu Properties item simply 'Properties' "
        "(never 'Hide Properties' / 'Show Properties' and never thread isPropertiesPresented "
        "into PathOverflowMenu in apps/ios/Spiti/Editor/Path/PathShell.swift)."
    )
    today = datetime.date.today()
    errors: list[str] = []

    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        regex = shell_re if path.name == "PathShell.swift" else hide_re
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = strip_line_comment(line)
            if regex.search(code):
                check_line_rule(
                    rel, lineno, line, "no-dynamic-properties-menu-label", guidance, today, errors
                )
    return errors


def check_no_unconditional_note_sort_section(root: pathlib.Path) -> list[str]:
    """Rule 37: keep Path Settings sidebar Sort scoped to folders via folderSidebarSortSection."""
    legacy_re = re.compile(r"\bnoteSortSection\s*\(")
    direct_view_re = re.compile(r"\bPathSortContentView\s*\(")
    guidance = (
        "Use `PathSettingsSectionItem.folderSidebarSortSection(store:sync:target:)` (returns nil for leaf notes) "
        "instead of unconditional `noteSortSection(` or direct `PathSortContentView(` outside PathAppearanceSheet.swift."
    )
    today = datetime.date.today()
    errors: list[str] = []

    for path in iter_ios_swift_files(root):
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = strip_line_comment(line)
            if legacy_re.search(code):
                check_line_rule(
                    rel, lineno, line, "no-unconditional-note-sort-section", guidance, today, errors
                )
            elif path.name != "PathAppearanceSheet.swift" and direct_view_re.search(code):
                check_line_rule(
                    rel, lineno, line, "no-unconditional-note-sort-section", guidance, today, errors
                )
    return errors


def check_no_ax_frontmost_ipc_in_perf_drivers(root: pathlib.Path) -> list[str]:
    """Rule 38: forbid synchronous AXUIElementCopyAttributeValue(..., kAXFrontmostAttribute) IPC in Mac UI drivers."""
    ax_frontmost_read_re = re.compile(r"\bAXUIElementCopyAttributeValue\b.*\bkAXFrontmostAttribute\b")
    guidance = (
        "Do not query `kAXFrontmostAttribute` via synchronous `AXUIElementCopyAttributeValue` IPC in "
        "`tools/verify-harness/` (blocks the driver on the target app's main thread and causes coordinated omission). "
        "Use non-blocking WindowServer Z-order via `CGWindowListCopyWindowInfo` instead."
    )
    today = datetime.date.today()
    errors: list[str] = []

    driver_dir = root / "tools" / "verify-harness"
    if not driver_dir.is_dir():
        return errors
    for path in sorted(driver_dir.rglob("*.swift")):
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = strip_line_comment(line)
            if ax_frontmost_read_re.search(code):
                check_line_rule(
                    rel, lineno, line, "no-ax-frontmost-ipc-in-perf-drivers", guidance, today, errors
                )
    return errors


def check_no_cli_member_presence_or_v1_only_commit_msg(root: pathlib.Path) -> list[str]:
    """Rule 39: CLI host edits must publish Presentity::External and CommitAttribution (v2) instead of set_open_note or v1-only format_agent_session_message."""
    today = datetime.date.today()
    errors: list[str] = []
    targets: list[pathlib.Path] = []
    for sub in ("tree_edit", "write_tx"):
        sub_dir = root / "crates" / "spiti-host" / "src" / sub
        if sub_dir.is_dir():
            targets.extend(
                p for p in sorted(sub_dir.rglob("*.rs"))
                if not p.name.endswith("_tests.rs") and p.name != "tests.rs"
            )
    member_presence_re = re.compile(r"\.set_open_note\s*\(")
    v1_commit_re = re.compile(r"\bformat_agent_session_message\s*\(")
    for path in targets:
        if not path.is_file():
            continue
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = strip_line_comment(line)
            if member_presence_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-cli-member-presence-or-v1-only-commit-msg",
                    "Do not call peer.set_open_note(...) for CLI edits (Presentity::Member is filtered out on owner devices); use publish_session_external_presence (Presentity::External).",
                    today,
                    errors,
                )
            if v1_commit_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-cli-member-presence-or-v1-only-commit-msg",
                    "Do not call format_agent_session_message(...) directly in CLI write paths (it drops CommitActor); use EditSession::commit_message() / format_commit_attribution.",
                    today,
                    errors,
                )
    return errors


def _strip_comments_preserving_strings(line: str) -> str:
    """Strip `//` line comments outside double-quoted string literals so `://` and `:///` stay intact."""
    in_string = False
    escaped = False
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch == "/" and i + 1 < n and line[i + 1] == "/":
                return line[:i]
        i += 1
    return line


def check_no_hardcoded_plugin_ids_in_core(root: pathlib.Path) -> list[str]:
    """Rule 40 (/correct): core path, link, and shell files must not hardcode specific plugin IDs or schemes."""
    today = datetime.date.today()
    errors: list[str] = []
    targets: list[pathlib.Path] = [
        root / "crates" / "notes-peer" / "src" / "logical_path.rs",
        root / "crates" / "spiti-host" / "src" / "cli_path.rs",
        root / "apps" / "android" / "core-domain" / "src" / "main" / "kotlin" / "io" / "f7z" / "spiti" / "domain" / "workspace" / "WorkspacePath.kt",
    ]
    for spiti_root in (root / "apps" / "ios" / "Spiti", root / "apps" / "ios" / "SpitiKit" / "Sources"):
        if spiti_root.is_dir():
            for swift_file in sorted(spiti_root.rglob("*.swift")):
                rel_name = swift_file.relative_to(spiti_root).as_posix()
                if rel_name in {"App/SpitiReviewFixtures.swift", "App/SpitiModules.swift"}:
                    continue
                targets.append(swift_file)
    plugin_literal_re = re.compile(r'"(?:tts29|mosaico|terminal|pad)(?::(?:///?)?)?"', re.IGNORECASE)
    guidance = (
        "Do not hardcode plugin IDs or URL schemes in core path, navigation, or shell files; "
        "route through SpitiExtensionPoints registries (`URLRouteRegistry`, `PaneRegistry`, "
        "`PluginSidebarAccessoryProviding`) and generic `notes_peer::logical_path::is_external_url`."
    )
    for path in targets:
        if not path.is_file():
            continue
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = _strip_comments_preserving_strings(line)
            if plugin_literal_re.search(code):
                check_line_rule(rel, lineno, line, "no-hardcoded-plugin-ids-in-core", guidance, today, errors)
    return errors


def check_plugin_host_perf_and_isolation(root: pathlib.Path) -> list[str]:
    """Rules 41-42 (/correct): prevent high-frequency @Published invalidation storms on SpitiExtensionHost and env-var isolation leaks in SpitiExtensionHost/plugins."""
    today = datetime.date.today()
    errors: list[str] = []

    host_file = root / "apps" / "ios" / "Spiti" / "Extensions" / "SpitiExtensionHost.swift"
    high_freq_prop_re = re.compile(
        r"\bvar\s+(?:sidebarAccessor\w*|linkPresentation\w*|noteData\w*|editorDecorations\w*)\b",
        re.IGNORECASE,
    )
    env_isolation_re = re.compile(
        r"\b(?:isBenchmarkIsolated|XCTestConfigurationFilePath|SPITI_UI_REVIEW_[A-Z0-9_]+|SPITI_BENCHMARK_[A-Z0-9_]+)\b"
    )

    if host_file.is_file():
        rel = host_file.relative_to(root)
        pending_published = False
        for lineno, line in enumerate(host_file.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            code = _strip_comments_preserving_strings(line)
            stripped = code.strip()
            has_published = "@Published" in code
            if (has_published or pending_published) and high_freq_prop_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-published-high-freq-plugin-host",
                    "Do not mark sidebar accessories, link presentations, noteData*, or editorDecorations* @Published on SpitiExtensionHost; use a non-@Published scoped PassthroughSubject/CurrentValueSubject or @Observable invalidator observed strictly in an isolated leaf view.",
                    today,
                    errors,
                )
                pending_published = False
            elif has_published and "var " not in code:
                pending_published = True
            elif stripped and not stripped.startswith("@"):
                pending_published = False

            if env_isolation_re.search(code):
                check_line_rule(
                    rel,
                    lineno,
                    line,
                    "no-plugin-env-isolation-leak",
                    "Do not read test/benchmark environment flags inside SpitiExtensionHost; inject an explicit Bool flag (e.g. sidebarAccessoriesEnabled) from the WorkspaceStore/SpitiApp composition boundary.",
                    today,
                    errors,
                )

    plugins_dir = root / "plugins"
    skip_dirs = {"build", ".build", ".swiftpm", "target", "DerivedData", "Tests"}
    env_scan_dirs = [plugins_dir, root / "apps" / "ios" / "SpitiExtensionPoints" / "Sources"]
    for scan_dir in env_scan_dirs:
        if not scan_dir.is_dir():
            continue
        for path in sorted(scan_dir.rglob("*.swift")):
            if any(part in skip_dirs for part in path.relative_to(scan_dir).parts):
                continue
            rel = path.relative_to(root)
            for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
                code = _strip_comments_preserving_strings(line)
                if env_isolation_re.search(code):
                    check_line_rule(
                        rel,
                        lineno,
                        line,
                        "no-plugin-env-isolation-leak",
                        "Do not read Spiti+ test/benchmark environment flags inside plugin or extension-point source files; inject dependencies or gate lifecycle at the host composition boundary.",
                        today,
                        errors,
                    )
    return errors


SWIFT_FILE_LINE_DEFAULT_CEILING = 1000
SWIFT_FILE_LINE_CEILINGS: dict[str, int] = {
    "apps/ios/Spiti/Shell/WorkspaceViews.swift": 2057,
    "apps/ios/Spiti/Store/WorkspaceStore.swift": 4361,
    "apps/ios/Spiti/Editor/Prose/SegmentedProseTextView.swift": 3538,
    "apps/ios/Spiti/Shell/WorkspaceSidebarOutlineView.swift": 3536,
    "apps/ios/Spiti/Editor/SegmentedEditorSession.swift": 3444,
    "apps/ios/Spiti/Editor/SegmentedNoteEditor.swift": 3065,
    "apps/ios/Spiti/Launcher/LauncherView.swift": 2614,
    "apps/ios/Spiti/Editor/Blocks/SegmentedLinkListSection.swift": 1993,
    "apps/ios/Spiti/Launcher/LauncherModel.swift": 1980,
    "apps/ios/SpitiKit/Sources/SpitiMarkdown/Prose/MarkdownProseParser.swift": 1781,
    "apps/ios/Spiti/App/SpitiApp.swift": 1737,
    "apps/ios/Spiti/Features/ViewDetailView.swift": 1643,
    "apps/ios/Spiti/Store/WorkspacePool.swift": 1620,
    "apps/ios/Spiti/Features/TodosView.swift": 1485,
    "apps/ios/SpitiKit/Sources/SpitiCore/Settings/LayeredSettings.swift": 1424,
    "apps/ios/Spiti/Store/WorkspaceSidebarTree.swift": 1408,
    "apps/ios/Spiti/Editor/SegmentedDocumentCodec.swift": 1319,
    "apps/ios/Spiti/Editor/Blocks/SegmentedChecklistSection.swift": 1289,
    "apps/ios/Spiti/App/SpitiReviewFixtures.swift": 1236,
    "apps/ios/Spiti/Features/KanbanBoardView.swift": 1078,
    "apps/ios/Spiti/Shell/WorkspaceNavigator.swift": 1066,
    "plugins/pad/SpitiPadPlugin/Sources/SpitiPadPlugin/PadUIPlugin.swift": 1063,
    "apps/ios/Spiti/Editor/Blocks/SegmentedInlineViewSection.swift": 1051,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/WorkspaceIndex.swift": 1041,
    "apps/ios/Spiti/Shell/WorkspaceLayoutController.swift": 1004,
}


def _count_swift_code_lines(lines: list[str]) -> int:
    """Count non-blank, non-comment Swift code lines while preserving `//` inside string literals."""
    count = 0
    in_block_comment = False
    for raw in lines:
        code = _strip_comments_preserving_strings(raw)
        if in_block_comment:
            end_idx = code.find("*/")
            if end_idx == -1:
                continue
            code = code[end_idx + 2 :]
            in_block_comment = False
        while "/*" in code:
            start_idx = code.find("/*")
            end_idx = code.find("*/", start_idx + 2)
            if end_idx == -1:
                code = code[:start_idx]
                in_block_comment = True
                break
            code = code[:start_idx] + code[end_idx + 2 :]
        if code.strip():
            count += 1
    return count


def check_swift_file_line_ceiling(root: pathlib.Path) -> list[str]:
    """Rule 43 (/correct): cap Swift file size at 1,000 code lines with a no-growth ratchet for existing monoliths."""
    today = datetime.date.today()
    errors: list[str] = []
    for swift_file in iter_ios_swift_files(root):
        rel_str = swift_file.relative_to(root).as_posix()
        raw_lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        code_lines = _count_swift_code_lines(raw_lines)
        ceiling = SWIFT_FILE_LINE_CEILINGS.get(rel_str, SWIFT_FILE_LINE_DEFAULT_CEILING)
        if code_lines <= ceiling:
            continue
        allowed = False
        for lineno, raw in enumerate(raw_lines[:5], start=1):
            is_ok, allow_err = is_allowed(raw, "swift-file-line-ceiling", today)
            if allow_err:
                errors.append(f"{rel_str}:{lineno}: [swift-file-line-ceiling] {allow_err}")
                allowed = True
                break
            if is_ok:
                allowed = True
                break
        if not allowed:
            errors.append(
                f"{rel_str}:1: [swift-file-line-ceiling] "
                f"File has {code_lines} non-comment code lines (ceiling {ceiling}, default cap {SWIFT_FILE_LINE_DEFAULT_CEILING}). "
                "Do not pile new responsibilities into oversized Swift files; extract a cohesive single-owner file "
                "(and register it in apps/ios/project.yml + `xcodegen generate --spec apps/ios/project.yml`)."
            )
    return errors


def print_structural_inventory(root: pathlib.Path) -> int:
    """Print oversized Swift files for architecture audits so intra-app monoliths cannot be missed."""
    rows: list[tuple[int, int, str]] = []
    for swift_file in iter_ios_swift_files(root):
        rel_str = swift_file.relative_to(root).as_posix()
        raw_lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        code_lines = _count_swift_code_lines(raw_lines)
        if code_lines > SWIFT_FILE_LINE_DEFAULT_CEILING:
            ceiling = SWIFT_FILE_LINE_CEILINGS.get(rel_str, SWIFT_FILE_LINE_DEFAULT_CEILING)
            rows.append((code_lines, ceiling, rel_str))
    rows.sort(reverse=True)
    print(f"Oversized Swift files (> {SWIFT_FILE_LINE_DEFAULT_CEILING} non-comment code lines): {len(rows)}")
    for code_lines, ceiling, rel_str in rows:
        delta = code_lines - ceiling
        status = f"OVER(+{delta})" if delta > 0 else (f"slack({delta})" if delta < 0 else "at-ceiling")
        print(f"  {code_lines:5d} code lines (ceiling {ceiling:4d}, {status:>10s})  {rel_str}")
    return 0


def _strip_swift_comments_and_strings(text: str) -> str:
    """Blank Swift // comments, nested /* ... */ block comments, and string literals while preserving line numbers."""
    out: list[str] = []
    n = len(text)
    i = 0
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.append("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.append("  ")
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            out.append("  ")
            i += 2
            continue
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if text[i : i + 3] == '"""':
            out.append("   ")
            i += 3
            while i < n:
                if text[i : i + 3] == '"""':
                    out.append("   ")
                    i += 3
                    break
                if text[i] == "\\" and i + 1 < n:
                    out.append("\n" if text[i + 1] == "\n" else "  ")
                    i += 2
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
            continue
        if ch == '"':
            out.append(" ")
            i += 1
            while i < n:
                if text[i] == "\\" and i + 1 < n:
                    out.append("  ")
                    i += 2
                elif text[i] == '"':
                    out.append(" ")
                    i += 1
                    break
                elif text[i] == "\n":
                    out.append("\n")
                    i += 1
                    break
                else:
                    out.append(" ")
                    i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _strip_python_line_comment(line: str) -> str:
    """Strip # comments from a single Python line without stripping inside quotes."""
    in_quote: str | None = None
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if in_quote:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_quote:
                in_quote = None
            i += 1
            continue
        if ch in ("'", '"'):
            in_quote = ch
            i += 1
            continue
        if ch == "#":
            return line[:i]
        i += 1
    return line


def check_no_animation_timelineview(root: pathlib.Path) -> list[str]:
    """Ban TimelineView(.animation) across single-line and multi-line Swift calls, ignoring comments and strings."""
    today = datetime.date.today()
    errors: list[str] = []
    rx = re.compile(r"\bTimelineView\s*\(\s*\.animation\b", re.MULTILINE)
    for swift_file in iter_ios_swift_files(root):
        rel = swift_file.relative_to(root)
        raw_text = swift_file.read_text(encoding="utf-8", errors="replace")
        raw_lines = raw_text.splitlines()
        cleaned = _strip_swift_comments_and_strings(raw_text)
        for match in rx.finditer(cleaned):
            lineno = cleaned.count("\n", 0, match.start()) + 1
            line = raw_lines[lineno - 1] if 1 <= lineno <= len(raw_lines) else ""
            check_line_rule(
                rel,
                lineno,
                line,
                "no-animation-timelineview",
                "Do not use TimelineView(.animation) for periodic/countdown UI (causes 30-120Hz SwiftUI layout churn); use .periodic(from:by:), .everyMinute, or Core Animation/implicit transitions instead.",
                today,
                errors,
            )
    return errors


WORKSPACE_STORE_PUBLISHED_ALLOWLIST: frozenset[str] = frozenset()


def check_workspace_store_published_ratchet(root: pathlib.Path) -> list[str]:
    """No-growth ratchet on @Published properties in WorkspaceStore.swift.

    Parses comment- and string-stripped Swift source across lines so multi-line
    attributes/modifiers and multiple declarations per line cannot bypass the ratchet.
    """
    today = datetime.date.today()
    errors: list[str] = []
    store_file = root / "apps" / "ios" / "Spiti" / "Store" / "WorkspaceStore.swift"
    if not store_file.is_file():
        return errors

    rel = store_file.relative_to(root)
    raw_text = store_file.read_text(encoding="utf-8", errors="replace")
    raw_lines = raw_text.splitlines()
    cleaned = _strip_swift_comments_and_strings(raw_text)

    published_var_re = re.compile(
        r"@Published\b"
        r"(?:\s|@\w+(?:\([^)]*\))?|\b(?:private|fileprivate|internal|public|open)(?:\s*\(\s*set\s*\))?|\b(?:nonisolated|lazy|weak|unowned|static|class|final|override)\b)*"
        r"\bvar\s+([A-Za-z_][A-Za-z0-9_]*)\b"
    )
    for match in published_var_re.finditer(cleaned):
        prop_name = match.group(1)
        if prop_name in WORKSPACE_STORE_PUBLISHED_ALLOWLIST:
            continue
        lineno = cleaned.count("\n", 0, match.start()) + 1
        line = raw_lines[lineno - 1] if 1 <= lineno <= len(raw_lines) else ""
        check_line_rule(
            rel,
            lineno,
            line,
            "no-new-published-workspace-store-property",
            f"Do not add new @Published property '{prop_name}' on root WorkspaceStore (global objectWillChange blast radius). Use a non-@Published PassthroughSubject/CurrentValueSubject or scoped leaf @Observable controller instead.",
            today,
            errors,
        )
    return errors


DIFF_HAZARD_SOURCE_SUFFIXES = frozenset(
    {".swift", ".rs", ".py", ".ts", ".tsx", ".kt", ".mjs", ".js"}
)
DIFF_HAZARD_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("animation-timelineview", re.compile(r"\bTimelineView\s*\(\s*\.animation\b")),
    ("timer-or-poll-loop", re.compile(r"\b(?:Timer\.scheduledTimer|Timer\.publish|DispatchSourceTimer|CADisplayLink|Task\.sleep|time\.sleep|tokio::time::interval)\b")),
    ("while-loop", re.compile(r"^\s*while\b")),
    ("ffi-wait-or-stream", re.compile(r"\b(?:wait_[a-z0-9_]+|subscribe_[a-z0-9_]+|RevisionObserver|StreamSubscription|wait_any_change|wait_session_properties|queryPlugin\s*\(|on_change)\b")),
    ("root-invalidation-broadcast", re.compile(r"@Published\b|\bobjectWillChange\.send\s*\(")),
    ("subprocess-spawn", re.compile(r"\b(?:subprocess\.run|subprocess\.Popen|Command::new|Process\(\))\b")),
]


def _is_hazard_source_path(rel_path: str) -> bool:
    p = pathlib.Path(rel_path)
    if p.suffix not in DIFF_HAZARD_SOURCE_SUFFIXES:
        return False
    lower_parts = {part.lower() for part in p.parts}
    if lower_parts & {"tests", "spititests", "spitiuireviewtests", "fixtures"}:
        return False
    name = p.name.lower()
    if name.startswith("test_") or name.endswith("tests.swift") or name.endswith("_test.rs"):
        return False
    return True


def scan_diff_hazards_from_text(diff_text: str) -> dict[str, object]:
    """Scan a unified git diff for reactive/async/invalidation hazard surfaces."""
    hazards: list[dict[str, object]] = []
    current_file: str | None = None
    current_line = 0
    in_hunk = False
    hunk_re = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")

    for raw in diff_text.splitlines():
        if raw.startswith("diff --git "):
            in_hunk = False
            current_file = None
            current_line = 0
            continue
        if not in_hunk and raw.startswith("+++ b/"):
            current_file = raw[6:].strip()
            current_line = 0
            continue
        if not in_hunk and raw.startswith("+++ "):
            current_file = None
            continue
        hunk = hunk_re.match(raw)
        if hunk:
            in_hunk = True
            current_line = int(hunk.group(1))
            continue
        if not in_hunk:
            continue
        if raw.startswith("+"):
            added = raw[1:]
            if current_file and _is_hazard_source_path(current_file):
                if current_file.endswith(".py"):
                    code = _strip_python_line_comment(added)
                else:
                    code = _strip_comments_preserving_strings(added)
                for kind, rx in DIFF_HAZARD_PATTERNS:
                    if rx.search(code):
                        hazards.append(
                            {
                                "file": current_file,
                                "line": current_line,
                                "kind": kind,
                                "snippet": added.strip()[:160],
                            }
                        )
            current_line += 1
        elif not raw.startswith("-"):
            current_line += 1

    return {
        "requiresSignalTrace": len(hazards) > 0,
        "hazards": hazards,
    }


def collect_live_git_diff(root: pathlib.Path, base_ref: str) -> str:
    """Collect live diff from merge-base(base_ref, HEAD) to working tree (committed + staged + unstaged) plus untracked source files."""
    mb = subprocess.run(
        ["git", "-C", str(root), "merge-base", base_ref, "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if mb.returncode != 0 or not mb.stdout.strip():
        detail = (mb.stderr or mb.stdout or f"cannot resolve base ref '{base_ref}'").strip()
        raise RuntimeError(f"git merge-base {base_ref} HEAD failed: {detail}")
    merge_base = mb.stdout.strip()

    chunks: list[str] = []
    live_diff = subprocess.run(
        ["git", "-C", str(root), "diff", "--no-color", merge_base],
        capture_output=True,
        text=True,
        check=False,
    )
    if live_diff.returncode != 0:
        detail = (live_diff.stderr or live_diff.stdout).strip()
        raise RuntimeError(f"git diff {merge_base} failed: {detail}")
    if live_diff.stdout:
        chunks.append(live_diff.stdout)

    untracked = subprocess.run(
        ["git", "-C", str(root), "ls-files", "--others", "--exclude-standard"],
        capture_output=True,
        text=True,
        check=False,
    )
    if untracked.returncode == 0:
        for rel in sorted(line.strip() for line in untracked.stdout.splitlines() if line.strip()):
            if not _is_hazard_source_path(rel):
                continue
            full = root / rel
            if not full.is_file():
                continue
            lines = full.read_text(encoding="utf-8", errors="replace").splitlines()
            synthetic = [f"diff --git a/{rel} b/{rel}", f"+++ b/{rel}", f"@@ -0,0 +1,{len(lines)} @@"] + [
                f"+{line}" for line in lines
            ]
            chunks.append("\n".join(synthetic))
    return "\n".join(chunks)


def print_diff_hazards(root: pathlib.Path, base_ref: str) -> int:
    try:
        diff_text = collect_live_git_diff(root, base_ref)
    except RuntimeError as exc:
        print(f"Spiti diff-hazards failed: {exc}", file=sys.stderr)
        return 1
    result = scan_diff_hazards_from_text(diff_text)
    print(json.dumps(result, indent=2))
    return 0


BIG_O_HEAVY_ALLOC_RATCHET: dict[str, int] = {
    "apps/ios/SpitiKit/Sources/SpitiPlatform/AudioPlaybackCoordinator.swift": 1,
    "plugins/terminal/SpitiTerminalPlugin/Sources/SpitiTerminalPlugin/TerminalCwdResolver.swift": 1,
}

BIG_O_NESTED_SCAN_RATCHET: dict[str, int] = {
    "apps/ios/Spiti/Commands/CommandPipeline.swift": 1,
    "apps/ios/Spiti/Features/KanbanColumnsEditorSheet.swift": 6,
    "apps/ios/Spiti/Commands/KeymapStore.swift": 2,
    "apps/ios/Spiti/Launcher/LauncherModel.swift": 1,
    "apps/ios/Spiti/Launcher/LauncherView.swift": 1,
    "apps/ios/Spiti/Store/LiveCollaboration.swift": 1,
    "apps/ios/Spiti/Shell/MacTabMountingSupport.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiMarkdown/Prose/MarkdownProseParser.swift": 1,
    "apps/ios/Spiti/Editor/Path/NoteChangesView.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/NoteDocument.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/NoteSummary.swift": 1,
    "apps/ios/Spiti/Commands/ParameterizedCommandCatalog.swift": 1,
    "apps/ios/Spiti/Editor/Path/PathAppearanceSheet.swift": 1,
    "apps/ios/Spiti/Extensions/SpitiExtensionHost.swift": 4,
    "apps/ios/Spiti/Editor/SegmentedDocumentCodec.swift": 9,
    "apps/ios/Spiti/Editor/SegmentedEditorNavigation.swift": 1,
    "apps/ios/Spiti/Editor/SegmentedEditorSession.swift": 4,
    "apps/ios/Spiti/Editor/Blocks/SegmentedInlineViewSection.swift": 1,
    "apps/ios/Spiti/Editor/Blocks/SegmentedLinkListSection.swift": 3,
    "apps/ios/Spiti/Editor/SegmentedNoteEditor.swift": 1,
    "apps/ios/Spiti/Editor/Prose/SegmentedProseTextView.swift": 2,
    "apps/ios/Spiti/App/SpitiApp.swift": 1,
    "apps/ios/Spiti/Features/TodosView.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/WorkspaceIndex.swift": 4,
    "apps/ios/Spiti/Shell/WorkspaceLayoutController.swift": 2,
    "apps/ios/Spiti/Store/WorkspacePool.swift": 2,
    "apps/ios/Spiti/Shell/WorkspaceSidebarOutlineView.swift": 1,
    "apps/ios/Spiti/Store/WorkspaceSidebarTree.swift": 1,
    "apps/ios/Spiti/Store/WorkspaceStore.swift": 6,
    "plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/MosaicoQuestionCardView.swift": 1,
}

BIG_O_LOOP_SHIFT_RATCHET: dict[str, int] = {
    "apps/ios/Spiti/Launcher/LauncherModel.swift": 2,
    "apps/ios/Spiti/Launcher/LauncherView.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/NoteChangesModel.swift": 1,
    "plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/MosaicoMarkdownView.swift": 1,
    "plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/MosaicoUIPlugin.swift": 1,
    "plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/MosaicoURLRouting.swift": 1,
}


def _mask_swift_strings_and_comments(line: str) -> str:
    """Strip `//` line comments and replace string literal contents with empty quotes."""
    in_string = False
    escaped = False
    out: list[str] = []
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
                out.append('"')
        else:
            if ch == '"':
                in_string = True
                out.append('"')
            elif ch == "/" and i + 1 < n and line[i + 1] == "/":
                break
            else:
                out.append(ch)
        i += 1
    return "".join(out)


def check_big_o_perf_heuristics(root: pathlib.Path) -> list[str]:
    """Rules 44-48: static heuristics catching accidental O(N^2) / O(N log N) / hot-path allocations."""
    today = datetime.date.today()
    errors: list[str] = []

    heavy_alloc_re = re.compile(
        r"\b(?:DateFormatter|ISO8601DateFormatter|NumberFormatter|ByteCountFormatter"
        r"|DateComponentsFormatter|RelativeDateTimeFormatter|DateIntervalFormatter)\s*\(\s*\)"
        r"|\bNSRegularExpression\s*\("
    )
    static_decl_re = re.compile(r"\bstatic\s+(?:let|var)\b")
    sort_start_re = re.compile(r"\.(?:sorted|sort)\s*(?:\([^)]*\))?\s*\{")
    sort_expensive_re = re.compile(
        r"\b(?:parseLogicalPathIdentity|logicalPathComparisonKey|pathTarget|parseISODate|parseFlexibleDate)\s*\("
        r"|\b(?:pathCatalog|WorkspacePath)\."
        r"|\b(?:DateFormatter|ISO8601DateFormatter|NSRegularExpression)\s*\("
    )
    loop_start_re = re.compile(
        r"\b(?:for|while)\b.*\{|\.(?:map|compactMap|flatMap|filter|forEach)\s*\{"
    )
    linear_scan_re = re.compile(r"\.(?:first|firstIndex|contains)\s*\(\s*where:")
    body_start_re = re.compile(r"\bvar\s+body\s*:\s*some\s+View\s*\{")
    body_scan_re = re.compile(
        r"\bstore\.(?:paths|entries|notes|items)\.(?:map|compactMap|filter|sorted)\b"
    )
    loop_shift_re = re.compile(
        r"\.removeFirst\s*\(\s*\)|\.index\s*\(\s*[^,]*startIndex\s*,\s*offsetBy:"
    )

    for swift_file in iter_ios_swift_files(root):
        rel_str = swift_file.relative_to(root).as_posix()
        raw_lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()

        brace_depth = 0
        static_closure_end_depth: int | None = None
        sort_depths: list[int] = []
        loop_depths: list[int] = []
        body_depth: int | None = None

        heavy_alloc_hits: list[int] = []
        nested_scan_hits: list[int] = []
        loop_shift_hits: list[int] = []

        for lineno, raw in enumerate(raw_lines, start=1):
            code = _mask_swift_strings_and_comments(raw)
            opens = code.count("{")
            closes = code.count("}")

            is_static_line = bool(static_decl_re.search(code))
            if is_static_line and opens > closes and static_closure_end_depth is None:
                static_closure_end_depth = brace_depth

            # Rule 44: non-static heavy formatter / NSRegularExpression allocation
            if heavy_alloc_re.search(code) and not is_static_line and static_closure_end_depth is None:
                allowed, allow_err = is_allowed(raw, "no-nonstatic-heavy-formatter-or-regex", today)
                if allow_err:
                    errors.append(f"{rel_str}:{lineno}: [no-nonstatic-heavy-formatter-or-regex] {allow_err}")
                elif not allowed:
                    heavy_alloc_hits.append(lineno)

            # Rule 45: expensive work inside .sorted { / .sort { comparators (zero ratchet)
            in_sort_hit = False
            if sort_start_re.search(code):
                if opens > closes:
                    sort_depths.append(brace_depth)
                elif sort_expensive_re.search(code):
                    in_sort_hit = True
            elif sort_depths and sort_expensive_re.search(code):
                in_sort_hit = True
            if in_sort_hit:
                check_line_rule(
                    pathlib.Path(rel_str),
                    lineno,
                    raw,
                    "no-expensive-work-in-sort-comparator",
                    "Do not call path/date parsing, FFI catalog lookups, or formatter/regex construction inside a .sorted/.sort comparator; precompute sort keys in O(N) before sorting (Schwartzian transform).",
                    today,
                    errors,
                )

            # Rule 46: nested linear predicate scan inside loops (per-file ratchet)
            if loop_depths and linear_scan_re.search(code):
                allowed, allow_err = is_allowed(raw, "no-nested-linear-scan-in-loop", today)
                if allow_err:
                    errors.append(f"{rel_str}:{lineno}: [no-nested-linear-scan-in-loop] {allow_err}")
                elif not allowed:
                    nested_scan_hits.append(lineno)

            # Rule 48: Array.removeFirst() or String.index(startIndex, offsetBy:) inside loops (per-file ratchet)
            if loop_depths and loop_shift_re.search(code):
                allowed, allow_err = is_allowed(raw, "no-linear-shift-or-string-offset-in-loop", today)
                if allow_err:
                    errors.append(f"{rel_str}:{lineno}: [no-linear-shift-or-string-offset-in-loop] {allow_err}")
                elif not allowed:
                    loop_shift_hits.append(lineno)

            if loop_start_re.search(code) and opens > closes:
                loop_depths.append(brace_depth)

            # Rule 47: full-workspace scan inside SwiftUI body (zero ratchet)
            if body_depth is not None and body_scan_re.search(code):
                check_line_rule(
                    pathlib.Path(rel_str),
                    lineno,
                    raw,
                    "no-full-workspace-scan-in-swiftui-body",
                    "Do not map/filter/sort store.paths or store.entries inside SwiftUI `var body: some View`; read a precomputed projection from the store/model instead.",
                    today,
                    errors,
                )
            if body_depth is None and body_start_re.search(code) and opens > closes:
                body_depth = brace_depth

            brace_depth += opens - closes
            if static_closure_end_depth is not None and brace_depth <= static_closure_end_depth:
                static_closure_end_depth = None
            while sort_depths and brace_depth <= sort_depths[-1]:
                sort_depths.pop()
            while loop_depths and brace_depth <= loop_depths[-1]:
                loop_depths.pop()
            if body_depth is not None and brace_depth <= body_depth:
                body_depth = None

        heavy_cap = BIG_O_HEAVY_ALLOC_RATCHET.get(rel_str, 0)
        if len(heavy_alloc_hits) > heavy_cap:
            errors.append(
                f"{rel_str}:{heavy_alloc_hits[heavy_cap]}: [no-nonstatic-heavy-formatter-or-regex] "
                f"Found {len(heavy_alloc_hits)} non-static formatter/NSRegularExpression allocations (ratchet ceiling {heavy_cap}). "
                "Hoist heavy Foundation formatters and NSRegularExpression instances to `private static let` (with NSLock if used across threads)."
            )

        nested_cap = BIG_O_NESTED_SCAN_RATCHET.get(rel_str, 0)
        if len(nested_scan_hits) > nested_cap:
            errors.append(
                f"{rel_str}:{nested_scan_hits[nested_cap]}: [no-nested-linear-scan-in-loop] "
                f"Found {len(nested_scan_hits)} nested .first(where:)/.firstIndex(where:)/.contains(where:) scans inside loops (ratchet ceiling {nested_cap}). "
                "Pre-index the searched collection into a Dictionary or Set before the loop to avoid accidental O(N*M) scaling."
            )

        shift_cap = BIG_O_LOOP_SHIFT_RATCHET.get(rel_str, 0)
        if len(loop_shift_hits) > shift_cap:
            errors.append(
                f"{rel_str}:{loop_shift_hits[shift_cap]}: [no-linear-shift-or-string-offset-in-loop] "
                f"Found {len(loop_shift_hits)} .removeFirst() or .index(...startIndex, offsetBy:) calls inside loops (ratchet ceiling {shift_cap}). "
                "Use index slicing (`array[start..<end]`) or incremental index advancement to avoid accidental O(N^2) loops."
            )

    return errors



TIMER_SLEEP_RATCHET: dict[str, int] = {
    "apps/backend/deploy/hooks/dispatch-mosaico.py": 1,
    "apps/backend/scripts/verify-note-query.py": 1,
    "apps/ios/SpitiKit/Sources/SpitiPlatform/AudioPlaybackCoordinator.swift": 2,
    "apps/ios/Spiti/Commands/CommandParameterBindingEngine.swift": 1,
    "apps/ios/Spiti/Features/ContactImporter.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiPlatform/DocumentPickerPresenter.swift": 1,
    "apps/ios/Spiti/Editor/Extensions/EditorAnnotationsOverlay.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/IdleRenderReview.swift": 1,
    "apps/ios/Spiti/Store/LiveCollaboration.swift": 3,
    "apps/ios/Spiti/Editor/Blocks/MarkdownInlineTextView.swift": 1,
    "apps/ios/Spiti/Editor/Path/NoteIconEditor.swift": 1,
    "apps/ios/SpitiKit/Sources/SpitiCore/Models/NotesFolder.swift": 1,
    "apps/ios/Spiti/Editor/Blocks/SegmentedChecklistSection.swift": 1,
    "apps/ios/Spiti/Editor/SegmentedEditorSession.swift": 2,
    "apps/ios/Spiti/Editor/Blocks/SegmentedLinkListSection.swift": 2,
    "apps/ios/Spiti/Editor/SegmentedNoteEditor.swift": 4,
    "apps/ios/Spiti/Editor/Prose/SegmentedProseTextView.swift": 3,
    "apps/ios/Spiti/App/SpitiApp.swift": 4,
    "apps/ios/Spiti/App/SpitiReviewFixtures.swift": 3,
    "apps/ios/Spiti/Features/TodosView.swift": 1,
    "apps/ios/Spiti/Shell/WorkspaceLayoutController.swift": 1,
    "apps/ios/Spiti/Store/WorkspacePool.swift": 1,
    "apps/ios/Spiti/Shell/WorkspaceRootView.swift": 1,
    "apps/ios/Spiti/Shell/WorkspaceSceneActions.swift": 1,
    "apps/ios/Spiti/Shell/WorkspaceSplitToolbars.swift": 1,
    "apps/ios/Spiti/Store/WorkspaceStore.swift": 1,
    "apps/ios/Spiti/Store/WorkspaceSyncCoordinator.swift": 2,
    "apps/ios/Spiti/Shell/WorkspaceViews.swift": 2,
    "apps/ios/Spiti/Store/WorkspaceWindowRegistry.swift": 1,
    "crates/notes-peer/src/group_mobile.rs": 7,
    "crates/notes-peer/src/presence.rs": 4,
    "crates/spiti-host/src/daemon.rs": 1,
    "crates/spiti-host/src/hooks/subprocess.rs": 1,
    "crates/spiti-host/src/hooks/watcher.rs": 1,
    "crates/spiti-host/src/node_launch.rs": 2,
    "crates/spiti-host/src/search_engine.rs": 1,
    "crates/spiti-host/src/watch.rs": 1,
    "plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/MosaicoMarkdownView.swift": 1,
    "plugins/terminal/SpitiTerminalPlugin/Sources/SpitiTerminalPlugin/TerminalSession.swift": 1,
    "plugins/tts29/SpitiTTS29Plugin/Sources/SpitiTTS29Plugin/Transports/TTS29PlayerBridgeClient.swift": 2,
}

TIMER_ALLOW_COMMENT_RE = re.compile(
    r"^\s*(?://|#)\s*timer-allow:\s*(retry-backoff|wire-heartbeat|debounce|ui-delay|timeout|watchdog|startup-wait)(?![-\w])(?:\s+\S.*)?$"
)


def _lex_c_like_lines(text: str, *, is_rust: bool) -> tuple[list[str], list[str]]:
    """Return (code_lines, line_comments) preserving exact line indices for Swift/Rust.
    Replaces string/char literals and comments with spaces in code_lines, and captures
    each line's `//` comment text in line_comments.
    """
    n = len(text)
    code_chars = list(text)
    comments_by_line: list[str] = [""] * (text.count("\n") + 1)
    line_idx = 0
    i = 0

    def blank(start: int, end: int) -> None:
        for k in range(start, end):
            if code_chars[k] != "\n":
                code_chars[k] = " "

    while i < n:
        ch = text[i]
        if ch == "\n":
            line_idx += 1
            i += 1
            continue
        # Line comment //
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            start = i
            while i < n and text[i] != "\n":
                i += 1
            if not comments_by_line[line_idx]:
                comments_by_line[line_idx] = text[start:i]
            blank(start, i)
            continue
        # Nested block comment /* ... */
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            start = i
            depth = 1
            i += 2
            while i < n and depth > 0:
                if text[i] == "\n":
                    line_idx += 1
                    i += 1
                elif text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            blank(start, i)
            continue
        # Rust raw strings r#"..."# / br#"..."#
        if is_rust and (ch == "r" or (ch in ("b", "c") and i + 1 < n and text[i + 1] == "r")):
            j = i + (2 if ch in ("b", "c") else 1)
            hashes = 0
            while j < n and text[j] == "#":
                hashes += 1
                j += 1
            if j < n and text[j] == '"':
                start = i
                i = j + 1
                closing = '"' + ("#" * hashes)
                while i < n:
                    if text[i] == "\n":
                        line_idx += 1
                        i += 1
                    elif text.startswith(closing, i):
                        i += len(closing)
                        break
                    else:
                        i += 1
                blank(start, i)
                continue
        # Rust char literals ('{', '}', '\'', '\u{...}', b'{') vs lifetimes ('a, '_)
        if is_rust and (ch == "'" or (ch == "b" and i + 1 < n and text[i + 1] == "'")):
            start = i
            j = i + (2 if ch == "b" else 1)
            if j < n and text[j] == "\\":
                j += 2
                while j < n and text[j] != "'" and text[j] != "\n":
                    j += 1
                if j < n and text[j] == "'":
                    j += 1
                    blank(start, j)
                    i = j
                    continue
            elif j + 1 < n and text[j] != "\n" and text[j + 1] == "'":
                j += 2
                blank(start, j)
                i = j
                continue
        # Swift multiline strings """..."""
        if not is_rust and text.startswith('"""', i):
            start = i
            i += 3
            while i < n:
                if text[i] == "\n":
                    line_idx += 1
                    i += 1
                elif text[i] == "\\" and i + 1 < n:
                    i += 2
                elif text.startswith('"""', i):
                    i += 3
                    break
                else:
                    i += 1
            blank(start, i)
            continue
        # Regular string literal "..."
        if ch == '"':
            start = i
            i += 1
            while i < n:
                if text[i] == "\n":
                    line_idx += 1
                    i += 1
                    break
                if text[i] == "\\" and i + 1 < n:
                    i += 2
                elif text[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            blank(start, i)
            continue
        i += 1

    return "".join(code_chars).splitlines(), comments_by_line


_RUST_CFG_TEST_INNER_RE = re.compile(r"#!\s*\[\s*cfg\s*\(\s*(?:test|all\s*\([^)]*\btest\b[^)]*\))\s*\)\s*\]")
_RUST_CFG_TEST_OUTER_RE = re.compile(r"#\s*\[\s*cfg\s*\(\s*(?:test|all\s*\([^)]*\btest\b[^)]*\))\s*\)\s*\]")


def _strip_rust_cfg_test_lines(code_lines: list[str]) -> list[str]:
    """Blank out #[cfg(test)] / #[cfg(all(test, ...))] / #![cfg(test)] items using lexed code lines."""
    if any(_RUST_CFG_TEST_INNER_RE.search(line) for line in code_lines):
        return [""] * len(code_lines)

    out: list[str] = []
    skip_depth: int | None = None
    saw_cfg_test = False
    for line in code_lines:
        stripped = line.strip()
        if skip_depth is not None:
            skip_depth += line.count("{") - line.count("}")
            out.append("")
            if skip_depth <= 0:
                skip_depth = None
            continue
        if _RUST_CFG_TEST_OUTER_RE.search(stripped):
            rest = _RUST_CFG_TEST_OUTER_RE.sub("", stripped).strip()
            out.append("")
            if "{" in rest:
                depth = rest.count("{") - rest.count("}")
                if depth > 0:
                    skip_depth = depth
            elif not (rest.endswith(";") or rest.endswith(",")):
                saw_cfg_test = True
            continue
        if saw_cfg_test:
            out.append("")
            if not stripped or stripped.startswith("#["):
                continue
            if "{" in line:
                depth = line.count("{") - line.count("}")
                if depth > 0:
                    skip_depth = depth
                saw_cfg_test = False
                continue
            if stripped.endswith(";") or stripped.endswith(","):
                saw_cfg_test = False
                continue
            continue
        out.append(line)
    return out


def _lex_python_lines(text: str) -> tuple[list[str], list[str]]:
    """Return (code_lines, line_comments) for Python via stdlib tokenize, blanking strings/docstrings/comments."""
    import io
    import tokenize

    raw_lines = text.splitlines()
    if not raw_lines:
        return [], []
    code_lines = [""] * len(raw_lines)
    comments = [""] * len(raw_lines)
    line_tokens: list[list[str]] = [[] for _ in raw_lines]
    try:
        for tok in tokenize.generate_tokens(io.StringIO(text).readline):
            tok_type, tok_str, (start_line, _), _, _ = tok
            idx = start_line - 1
            if idx < 0 or idx >= len(raw_lines):
                continue
            if tok_type == tokenize.COMMENT:
                comments[idx] = tok_str
            elif tok_type in (tokenize.STRING, tokenize.NL, tokenize.NEWLINE, tokenize.INDENT, tokenize.DEDENT, tokenize.ENDMARKER):
                continue
            else:
                line_tokens[idx].append(tok_str)
    except tokenize.TokenError:
        for idx, line in enumerate(raw_lines):
            stripped = line.lstrip()
            if stripped.startswith("#"):
                comments[idx] = stripped
            else:
                code_lines[idx] = line
        return code_lines, comments
    for idx, toks in enumerate(line_tokens):
        code_lines[idx] = " ".join(toks)
    return code_lines, comments


def _build_rust_timer_regex(code_text: str) -> re.Pattern[str]:
    alts = [
        r"\btokio\s*::\s*time\s*::\s*(?:sleep|sleep_until|interval|interval_at)\s*\(",
        r"\bstd\s*::\s*thread\s*::\s*sleep\s*\(",
        r"\bthread\s*::\s*sleep\s*\(",
    ]
    if re.search(r"\buse\s+tokio\s*::[^;]*\btime\s*::", code_text, re.DOTALL):
        alts.append(r"(?<!\.)\b(?:sleep|sleep_until|interval|interval_at)\s*\(")
    if re.search(r"\buse\s+std\s*::[^;]*\bthread\s*::[^;]*\bsleep\b", code_text, re.DOTALL):
        alts.append(r"(?<!\.)\bsleep\s*\(")
    return re.compile("|".join(alts))


def _build_python_timer_regex(code_text: str) -> re.Pattern[str]:
    # Note: _lex_python_lines joins tokens with single spaces (e.g., `time . sleep (`).
    alts = [
        r"\btime\s*\.\s*sleep\s*\(",
        r"\basyncio\s*\.\s*sleep\s*\(",
        r"\bthreading\s*\.\s*Timer\s*\(",
    ]
    # Handle `import time as t` / `import asyncio as a` / `from time import sleep [as s]`
    for m in re.finditer(r"\bimport\s+(?:time|asyncio)\s+as\s+(\w+)\b", code_text):
        alts.append(rf"\b{re.escape(m.group(1))}\s*\.\s*sleep\s*\(")
    for m in re.finditer(r"\bfrom\s+(?:time|asyncio)\s+import\s+sleep(?:\s+as\s+(\w+))?\b", code_text):
        name = m.group(1) or "sleep"
        alts.append(rf"(?<!\.\s)\b{re.escape(name)}\s*\(")
    for m in re.finditer(r"\bfrom\s+threading\s+import\s+Timer(?:\s+as\s+(\w+))?\b", code_text):
        name = m.group(1) or "Timer"
        alts.append(rf"(?<!\.\s)\b{re.escape(name)}\s*\(")
    return re.compile("|".join(alts))


_SWIFT_TIMER_RE = re.compile(
    r"\bTimer\s*\.\s*(?:scheduledTimer|publish)\b"
    r"|\bTimer\s*\(\s*timeInterval\s*:"
    r"|\bTask\s*\.\s*sleep\b"
    r"|\bThread\s*\.\s*sleep\b"
    r"|\bDispatchSource\s*\.\s*makeTimerSource\b"
    r"|\.\s*asyncAfter\s*\("
    r"|\.\s*sleep\s*\(\s*(?:until|for)\s*:"
)


def check_no_unannotated_timers_or_sleeps(root: pathlib.Path) -> list[str]:
    """Forbid new unannotated timer/sleep calls across production Swift, Rust, and Python code."""
    scan_roots = [
        ("apps/ios/Spiti", ".swift"),
        ("apps/ios/SpitiKit/Sources", ".swift"),
        ("apps/ios/SpitiExtensionPoints/Sources", ".swift"),
        ("apps/ios/SpitiCaptureKit", ".swift"),
        ("apps/ios/SpitiMacBridge", ".swift"),
        ("apps/ios/SpitiShareExtension", ".swift"),
        ("plugins", ".swift"),
        ("crates", ".rs"),
        ("apps/backend/src", ".rs"),
        ("plugins", ".rs"),
        ("apps/backend/deploy/hooks", ".py"),
        ("apps/backend/scripts", ".py"),
    ]
    skip_parts = {"Tests", "SpitiTests", "SpitiUIReviewTests", "tests", "examples", "benches", ".build", "target"}
    errors: list[str] = []

    for base_rel, ext in scan_roots:
        base = root / base_rel
        if not base.exists():
            continue
        for path in sorted(base.rglob(f"*{ext}")):
            if not path.is_file():
                continue
            rel_path = path.relative_to(root)
            rel = rel_path.as_posix()
            # Only check relative path parts (never parent directories outside root).
            if set(rel_path.parts) & skip_parts:
                continue
            if ext == ".rs" and (path.name == "tests.rs" or path.name.endswith("_tests.rs")):
                continue
            if base_rel == "plugins" and ext == ".swift" and "/Sources/" not in rel:
                continue
            if base_rel == "plugins" and ext == ".rs" and "/rust/src/" not in rel:
                continue
            if base_rel == "crates" and "/src/" not in rel:
                continue

            raw = path.read_text(encoding="utf-8", errors="ignore")
            if ext == ".swift":
                code_lines, comments = _lex_c_like_lines(raw, is_rust=False)
                rx = _SWIFT_TIMER_RE
            elif ext == ".rs":
                lexed_lines, comments = _lex_c_like_lines(raw, is_rust=True)
                code_lines = _strip_rust_cfg_test_lines(lexed_lines)
                rx = _build_rust_timer_regex("\n".join(code_lines))
            else:
                code_lines, comments = _lex_python_lines(raw)
                rx = _build_python_timer_regex("\n".join(code_lines))

            unannotated_lines: list[int] = []
            for idx, code_line in enumerate(code_lines, start=1):
                if not code_line.strip():
                    continue
                if rx.search(code_line):
                    inline_comment = comments[idx - 1]
                    if inline_comment and TIMER_ALLOW_COMMENT_RE.match(inline_comment):
                        continue
                    # Allow a preceding pure-comment line immediately above the call.
                    if idx >= 2 and not code_lines[idx - 2].strip():
                        prev_comment = comments[idx - 2]
                        if prev_comment and TIMER_ALLOW_COMMENT_RE.match(prev_comment):
                            continue
                    unannotated_lines.append(idx)

            cap = TIMER_SLEEP_RATCHET.get(rel, 0)
            if len(unannotated_lines) > cap:
                first_new = unannotated_lines[cap]
                errors.append(
                    f"{rel}:{first_new}: [no-unannotated-timer-or-sleep] "
                    f"Found {len(unannotated_lines)} unannotated timer/sleep call(s) (ratchet ceiling {cap}). "
                    "Use an event-driven signal/watcher instead of polling, or add an explicit non-polling "
                    "`timer-allow: retry-backoff|wire-heartbeat|debounce|ui-delay|timeout|watchdog|startup-wait` comment."
                )
    return errors


def check_no_composite_command_ui_jargon(root: pathlib.Path) -> list[str]:
    """Forbid deleted Settings -> Composite Commands UI views and 'Composite Command' UI jargon."""
    errors: list[str] = []
    banned_patterns = [
        (re.compile(r"\bComposite\s+Commands?\b", re.IGNORECASE), "Composite Command(s) UI jargon"),
        (re.compile(r"\bCommandPipelineSettingsView\b"), "deleted CommandPipelineSettingsView"),
        (re.compile(r"\bCommandStepEditorView\b"), "deleted CommandStepEditorView"),
        (re.compile(r"settings-composite-commands-row"), "deleted Settings Composite Commands row"),
        (re.compile(r"\bcase\s+compositeCommands\b"), "deleted SettingsDestination.compositeCommands"),
    ]
    roots = [
        root / "apps" / "ios" / "Spiti",
        root / "apps" / "ios" / "SpitiKit" / "Sources",
        root / "apps" / "ios" / "SpitiExtensionPoints",
        root / "plugins",
    ]
    for base in roots:
        if not base.exists():
            continue
        for swift_file in base.rglob("*.swift"):
            if ".build" in swift_file.parts:
                continue
            rel = swift_file.relative_to(root).as_posix()
            for lineno, line in enumerate(swift_file.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
                for pattern, label in banned_patterns:
                    if pattern.search(line):
                        errors.append(
                            f"{rel}:{lineno}: [no-composite-command-ui-jargon] Found {label}. "
                            "Use Cmd+P piping and Save as Command without Composite Command UI jargon or Settings screens."
                        )
    return errors


def check_no_deleted_code_tombstone_tests(root: pathlib.Path) -> list[str]:
    """Rule 49 (/correct): forbid tombstone tests asserting deleted code/verbs/events/menus stay rejected."""
    today = datetime.date.today()
    rule = "no-deleted-code-tombstone-tests"
    errors: list[str] = []
    skip_dirs = {"build", ".build", ".swiftpm", "target", "DerivedData"}

    patterns = [
        (
            re.compile(
                r"\b(?:func\s+test|fn\s+)[A-Za-z0-9_]*?"
                r"(?:(?:Rejects|Omits|Disallows|Forbids|NoLonger)(?:Removed|Deleted|Retired|Obsolete)"
                r"|(?:Removed|Deleted|Retired|Obsolete)[A-Za-z0-9_]*(?:Rejects|Rejected|Omits|Omitted|Absent|Throws|Error)"
                r"|(?:rejects?|omits?|disallows?|forbids?)_(?:removed|deleted|retired|obsolete)"
                r"|(?:removed|deleted|retired|obsolete)_[a-z0-9_]*(?:reject|omit|absent|err))"
            ),
            "tombstone test name asserting deleted behavior stays absent",
        ),
        (
            re.compile(
                r"(?:rejects?|omits?|disallows?|forbids?|expected)\s+(?:all\s+\d+\s+)?"
                r"(?:removed|deleted|retired|obsolete)\s+"
                r"(?:verb|op|ops|event|events|rpc|subcommand|subcmd|field|fields|variant|variants|menu|menus|widget|widgets|command|commands|key|keys|flag|flags|option|options|tab|tabs)\b"
                r"|\b(?:removed|deleted|retired|obsolete)\s+"
                r"(?:verb|op|ops|event|events|rpc|subcommand|subcmd|field|fields|variant|variants|menu|menus|widget|widgets|command|commands|key|keys|flag|flags|option|options|tab|tabs)\s+"
                r"(?:is|are|must\s+be|should\s+be|to\s+be)\s+(?:rejected|omitted|absent|disallowed|forbidden)\b",
                re.IGNORECASE,
            ),
            "tombstone assertion for removed/deleted symbol",
        ),
        (
            re.compile(
                r"\b(?:let|for)\s+(?:removed|deleted|retired|obsolete)_"
                r"(?:verb|op|ops|event|events|rpc|subcommand|subcmd|command|menu|widget|variant)s?\b"
            ),
            "tombstone binding iterating/invoking removed/deleted symbol",
        ),
    ]

    scan_specs: list[tuple[pathlib.Path, str]] = [
        (root / "apps" / "ios" / "SpitiTests", "*.swift"),
        (root / "apps" / "ios" / "SpitiUIReviewTests", "*.swift"),
        (root / "apps" / "backend" / "tests", "*.rs"),
    ]
    crates_dir = root / "crates"
    if crates_dir.is_dir():
        for sub in sorted(crates_dir.iterdir()):
            if not sub.is_dir():
                continue
            for folder in ("src", "tests"):
                candidate = sub / folder
                if candidate.is_dir():
                    scan_specs.append((candidate, "*.rs"))
    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for tests_dir in sorted(plugins_dir.rglob("Tests")):
            if tests_dir.is_dir() and not any(p in skip_dirs for p in tests_dir.relative_to(root).parts):
                scan_specs.append((tests_dir, "*.swift"))
        for rust_dir in sorted(plugins_dir.glob("*/rust")):
            for folder in ("src", "tests"):
                candidate = rust_dir / folder
                if candidate.is_dir():
                    scan_specs.append((candidate, "*.rs"))

    seen: set[pathlib.Path] = set()
    for base, glob_pat in scan_specs:
        if not base.is_dir():
            continue
        for path in sorted(base.rglob(glob_pat)):
            rel_parts = path.relative_to(root).parts
            if any(part in skip_dirs for part in rel_parts):
                continue
            resolved = path.resolve()
            if resolved in seen:
                continue
            seen.add(resolved)
            rel = path.relative_to(root).as_posix()
            for lineno, raw_line in enumerate(
                path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1
            ):
                allowed, allow_err = is_allowed(raw_line, rule, today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [{rule}] {allow_err}")
                    continue
                if allowed:
                    continue
                code = _strip_comments_preserving_strings(raw_line)
                if not code.strip():
                    continue
                for pat, label in patterns:
                    if pat.search(code):
                        errors.append(
                            f"{rel}:{lineno}: [{rule}] Found {label}. "
                            "Delete tests for removed code/events/verbs instead of asserting they stay absent; test live behavior instead."
                        )
                        break
    return errors


def check_no_manual_spiti_uri_codec(root: pathlib.Path) -> list[str]:
    """Ban manual spiti://, notes.f7z.io/{invite,pair}, and triple-slash plugin URI shims outside workspace_url.rs."""
    errors: list[str] = []
    forbidden_re = re.compile(
        r'"(?:spiti://[^"]*|https://notes\.f7z\.io/(?:invite|pair)[^"]*|#(?:peer|pair)\.[^"]*|tts29:///[^"]*|mosaico:///[^"]*)"'
    )
    allowed_paths = {
        "crates/notes-peer/src/workspace_url.rs",
        "apps/backend/src/bin/spiti_cli.rs",
        "apps/ios/Spiti/Commands/ExecutableCommand.swift",
        "apps/ios/Spiti/App/SpitiReviewFixtures.swift",
    }
    scan_roots = [
        root / "apps/ios/Spiti",
        root / "apps/ios/SpitiKit/Sources",
        root / "apps/ios/SpitiExtensionPoints/Sources",
        root / "crates",
        root / "apps/backend/src",
    ]
    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for p in sorted(plugins_dir.iterdir()):
            for sub in (p / "ios/Sources", p / "rust/src"):
                if sub.is_dir():
                    scan_roots.append(sub)
            for swift_pkg in sorted(p.glob("Spiti*Plugin/Sources")):
                if swift_pkg.is_dir():
                    scan_roots.append(swift_pkg)

    for base in scan_roots:
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if path.suffix not in (".swift", ".rs"):
                continue
            rel = path.relative_to(root).as_posix()
            if rel in allowed_paths:
                continue
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            in_cfg_test = False
            for lineno, line in enumerate(lines, start=1):
                stripped = line.strip()
                if path.suffix == ".rs" and stripped.startswith("#[cfg(test)]"):
                    in_cfg_test = True
                if in_cfg_test:
                    break
                code = line.split("//", 1)[0]
                if forbidden_re.search(code):
                    errors.append(
                        f"{rel}:{lineno}: [no-manual-spiti-uri-codec] "
                        "Do not hand-parse or hand-format spiti://, notes.f7z.io/{invite,pair}, or triple-slash plugin URIs; "
                        "delegate to crates/notes-peer/src/workspace_url.rs (parse_spiti_url / format_spiti_url) or the scheme owner's codec."
                    )
    return errors


def check_no_deleted_omnibar_placement_abstractions(root: pathlib.Path) -> list[str]:
    """Rule 50: forbid re-introducing deleted Omnibar, placement, preset, and `.ask` abstractions."""
    today = datetime.date.today()
    rule = "no-deleted-omnibar-placement-abstractions"
    errors: list[str] = []
    skip_dirs = {"build", ".build", ".swiftpm", "target", "DerivedData"}

    banned_patterns: list[tuple[re.Pattern[str], str]] = [
        (re.compile(r"\bPanePlacement\b"), "PanePlacement"),
        (re.compile(r"\bOpenDisposition\b"), "OpenDisposition"),
        (re.compile(r"\bLauncherURLAction\b"), "LauncherURLAction"),
        (
            re.compile(r"\bLauncherItem\s*\.\s*Kind\s*\.\s*urlAction\b|\bcase\s+urlAction\b"),
            "LauncherItem.Kind.urlAction",
        ),
        (re.compile(r"\bLauncherItem\s*\.\s*Kind\s*\.\s*create\b"), "LauncherItem.Kind.create"),
        (
            re.compile(r"\bCommandTarget\s*\.\s*launcherPreset\b|(?:\bcase\s+|\.)launcherPreset\b"),
            "CommandTarget.launcherPreset",
        ),
        (re.compile(r"\bCommandParameterID\s*\.\s*splitSize\b"), "CommandParameterID.splitSize"),
        (re.compile(r"\bCommandSemanticType\s*\.\s*splitSize\b"), "CommandSemanticType.splitSize"),
        (
            re.compile(r"\bParameterProvenance\s*\.\s*typeDynamic\b|(?:\bcase\s+|\.)typeDynamic\b"),
            "ParameterProvenance.typeDynamic",
        ),
        (re.compile(r"\bCommandStepArgument\s*\.\s*ask\b"), "CommandStepArgument.ask"),
        (re.compile(r"\baskParameters\b"), "askParameters"),
        (re.compile(r"\btryFocusOtherWindowOwningLayout\b"), "tryFocusOtherWindowOwningLayout"),
        (re.compile(r"\bPaneTargetName\b"), "PaneTargetName"),
        (re.compile(r"\bPaneCommandTarget\b"), "PaneCommandTarget"),
    ]

    scan_roots: list[pathlib.Path] = [
        root / "apps" / "ios" / "Spiti",
        root / "apps" / "ios" / "SpitiKit" / "Sources",
        root / "apps" / "ios" / "SpitiExtensionPoints",
        root / "apps" / "ios" / "SpitiTests",
        root / "apps" / "ios" / "SpitiUIReviewTests",
        root / "plugins",
    ]
    seen: set[pathlib.Path] = set()
    for base in scan_roots:
        if not base.is_dir():
            continue
        for swift_file in sorted(base.rglob("*.swift")):
            rel_parts = swift_file.relative_to(root).parts
            if any(part in skip_dirs for part in rel_parts):
                continue
            resolved = swift_file.resolve()
            if resolved in seen:
                continue
            seen.add(resolved)
            rel = swift_file.relative_to(root)
            raw_text = swift_file.read_text(encoding="utf-8", errors="replace")
            raw_lines = raw_text.splitlines()
            cleaned = _strip_swift_comments_and_strings(raw_text)
            for pattern, symbol in banned_patterns:
                for match in pattern.finditer(cleaned):
                    lineno = cleaned.count("\n", 0, match.start()) + 1
                    line = raw_lines[lineno - 1] if 1 <= lineno <= len(raw_lines) else ""
                    check_line_rule(
                        rel,
                        lineno,
                        line,
                        rule,
                        f"Deleted Omnibar/placement abstraction `{symbol}` must not be re-introduced; "
                        "use generated `Disposition`, unified command targets, and typed parameter bindings instead.",
                        today,
                        errors,
                    )
    return errors


def check_json_decoding_boundaries(root: pathlib.Path) -> list[str]:
    """Enforce single-boundary JSON decoding and UniFFI transport isolation (069-json-decoding-boundaries)."""
    today = datetime.date.today()
    errors: list[str] = []
    skip_dirs = {"build", ".build", ".swiftpm", "target", "DerivedData"}

    json_codec_re = re.compile(r"\b(?:JSONDecoder|JSONEncoder|JSONSerialization)\b")
    import_swiftui_re = re.compile(r"^\s*(?:@[\w()]+\s+)*import\s+SwiftUI\b")
    import_plugin_kit_re = re.compile(r"^\s*(?:@[\w()]+\s+)*import\s+SpitiExtensionPoints\b")
    import_spiti_host_re = re.compile(r"^\s*(?:@[\w()]+\s+)*import\s+SpitiHost\b")
    import_notes_peer_re = re.compile(r"^\s*(?:@[\w()]+\s+)*import\s+NotesPeer\b")
    spi_host_transport_re = re.compile(r"@_spi\(\s*SpitiHostTransport\s*\)\s+import\b")
    raw_notes_peer_json_re = re.compile(
        r"\b[a-z]\w*Json\s*\("
        r"|\b[a-z]\w*Json\s*:"
        r"|\.\w*Json\b"
        r"|\.readVirtualResource\s*\(\s*logicalPath\s*:"
        r"|\.subscribeVirtualStream\s*\("
        r"|\.invokeVirtualAction\s*\(\s*logicalPath\s*:"
        r"|\.invokePluginAction\s*\(\s*pluginId\s*:"
        r"|\.queryPlugin\s*\(\s*pluginId\s*:"
        r"|\.subscribePluginStream\s*\("
        r"|\.invokePluginNoteAction\s*\("
        r"|\.setPluginLocalConfig\s*\(\s*pluginId\s*:"
        r"|\.setPluginGroupSettingsJson\s*\("
        r"|\.savePluginMountOptions\s*\("
        r"|\.setPathSettings(?:IfUnchanged)?\s*\("
        r"|\.pathSettings\s*\(\s*\)"
        r"|\.pluginMounts\s*\(\s*\)"
        r"|\.pluginGroupSettings\s*\(\s*\)"
        r"|\.upsertPluginMount\s*\("
        r"|\b(?:FfiMountBinding|FfiArtifactPayload|FfiProviderActionResult|FfiPluginNoteActionResult)\b"
    )

    def _is_in_bridges(rel: str) -> bool:
        return (
            rel.startswith("apps/ios/Spiti/Bridges/")
            or rel.startswith("apps/ios/SpitiKit/Sources/SpitiCore/Bridges/")
            or rel.startswith("apps/ios/SpitiKit/Sources/SpitiMacHost/")
        )

    def _is_in_mac_host(rel: str) -> bool:
        return rel.startswith("apps/ios/SpitiKit/Sources/SpitiMacHost/")

    def _is_plugin_transport(rel_parts: tuple[str, ...]) -> bool:
        # plugins/**/Sources/<Module>/Transports/...
        try:
            idx = rel_parts.index("Sources")
        except ValueError:
            return False
        return len(rel_parts) > idx + 3 and rel_parts[idx + 2] == "Transports"

    for swift_file in iter_ios_swift_files(root):
        rel = swift_file.relative_to(root).as_posix()
        rel_parts = swift_file.relative_to(root).parts
        raw_text = swift_file.read_text(encoding="utf-8", errors="replace")
        raw_lines = raw_text.splitlines()
        stripped_lines = _strip_swift_comments_and_strings(raw_text).splitlines()
        if len(stripped_lines) < len(raw_lines):
            stripped_lines.extend([""] * (len(raw_lines) - len(stripped_lines)))

        imports_swiftui = any(import_swiftui_re.match(l) for l in stripped_lines)
        imports_notes_peer = any(import_notes_peer_re.match(l) for l in stripped_lines)
        in_plugins_sources = rel_parts[0] == "plugins" and "Sources" in rel_parts
        in_plugin_transport = in_plugins_sources and _is_plugin_transport(rel_parts)
        in_bridges = _is_in_bridges(rel)

        for lineno, (raw_line, code) in enumerate(zip(raw_lines, stripped_lines), start=1):
            if not code.strip():
                continue

            if imports_swiftui and json_codec_re.search(code):
                allowed, allow_err = is_allowed(raw_line, "no-json-codec-in-swiftui", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-json-codec-in-swiftui] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-json-codec-in-swiftui] Do not use JSONDecoder/JSONEncoder/JSONSerialization in a SwiftUI-importing file; move decoding to a non-SwiftUI boundary store, codec, or bridge."
                    )

            if in_plugins_sources:
                if in_plugin_transport:
                    if import_swiftui_re.match(code) or import_plugin_kit_re.match(code):
                        allowed, allow_err = is_allowed(raw_line, "no-json-codec-outside-plugin-transports", today)
                        if allow_err:
                            errors.append(f"{rel}:{lineno}: [no-json-codec-outside-plugin-transports] {allow_err}")
                        elif not allowed:
                            errors.append(
                                f"{rel}:{lineno}: [no-json-codec-outside-plugin-transports] Plugin transport files under Sources/*/Transports/ must not import SwiftUI or SpitiExtensionPoints."
                            )
                elif json_codec_re.search(code):
                    allowed, allow_err = is_allowed(raw_line, "no-json-codec-outside-plugin-transports", today)
                    if allow_err:
                        errors.append(f"{rel}:{lineno}: [no-json-codec-outside-plugin-transports] {allow_err}")
                    elif not allowed:
                        errors.append(
                            f"{rel}:{lineno}: [no-json-codec-outside-plugin-transports] Do not use JSONDecoder/JSONEncoder/JSONSerialization in plugin sources outside Sources/*/Transports/; use SpitiExtensionPoints typed APIs."
                        )

            if not in_bridges and import_spiti_host_re.match(code):
                allowed, allow_err = is_allowed(raw_line, "no-spiti-host-import-outside-bridges", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-spiti-host-import-outside-bridges] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-spiti-host-import-outside-bridges] Do not import SpitiHost outside apps/ios/Spiti/Bridges/; route through MacControlHostBridge or MacAppCommandServer."
                    )

            if not in_bridges and spi_host_transport_re.search(code):
                allowed, allow_err = is_allowed(raw_line, "no-spi-host-transport-outside-bridges", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-spi-host-transport-outside-bridges] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-spi-host-transport-outside-bridges] Do not import @_spi(SpitiHostTransport) outside apps/ios/Spiti/Bridges/."
                    )

            if imports_notes_peer and not in_bridges and raw_notes_peer_json_re.search(code):
                allowed, allow_err = is_allowed(raw_line, "no-raw-notes-peer-json-outside-bridges", today)
                if allow_err:
                    errors.append(f"{rel}:{lineno}: [no-raw-notes-peer-json-outside-bridges] {allow_err}")
                elif not allowed:
                    errors.append(
                        f"{rel}:{lineno}: [no-raw-notes-peer-json-outside-bridges] Do not touch raw NotesPeer JSON FFI methods or wire types outside apps/ios/Spiti/Bridges/; route through PathSettingsBridge, VirtualMountsBridge, or NoteObservationBridge."
                    )

    # Also enforce no @_spi(SpitiHostTransport) import in plugins/**/Tests/.
    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for tests_dir in sorted(plugins_dir.rglob("Tests")):
            if not tests_dir.is_dir():
                continue
            if any(part in skip_dirs for part in tests_dir.relative_to(root).parts):
                continue
            for swift_file in sorted(tests_dir.rglob("*.swift")):
                rel = swift_file.relative_to(root).as_posix()
                raw_text = swift_file.read_text(encoding="utf-8", errors="replace")
                raw_lines = raw_text.splitlines()
                stripped_lines = _strip_swift_comments_and_strings(raw_text).splitlines()
                if len(stripped_lines) < len(raw_lines):
                    stripped_lines.extend([""] * (len(raw_lines) - len(stripped_lines)))
                for lineno, (raw_line, code) in enumerate(zip(raw_lines, stripped_lines), start=1):
                    if spi_host_transport_re.search(code):
                        allowed, allow_err = is_allowed(raw_line, "no-spi-host-transport-outside-bridges", today)
                        if allow_err:
                            errors.append(f"{rel}:{lineno}: [no-spi-host-transport-outside-bridges] {allow_err}")
                        elif not allowed:
                            errors.append(
                                f"{rel}:{lineno}: [no-spi-host-transport-outside-bridges] Do not import @_spi(SpitiHostTransport) in plugin tests; use SpitiExtensionPoints public typed APIs."
                            )

    return errors


def check_placement_vocabulary_sync(root: pathlib.Path) -> list[str]:
    gen_script = root / "tools" / "gen_placement_vocabulary.py"
    if not gen_script.is_file():
        return []
    res = subprocess.run(
        [sys.executable, str(gen_script), "--check", "--root", str(root)],
        cwd=str(root),
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or "").strip()
        return [f"[placement-vocabulary-sync] {detail}"]
    return []


SPITI_HOST_RUST_PROD_LINE_CEILING = 900


def _count_rust_prod_lines(lines: list[str]) -> int:
    """Count non-test lines in a Rust file, stripping only #[cfg(...test...)] mod blocks."""
    cfg_test_re = re.compile(r"^\s*#\[cfg\(.*test")
    mod_decl_re = re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?mod\s+[A-Za-z0-9_]+\s*\{")
    attr_or_blank_re = re.compile(r"^\s*(?:#\[.*\]|//.*)?$")
    prod = 0
    i = 0
    n = len(lines)
    while i < n:
        if cfg_test_re.match(lines[i]):
            # Look ahead past stacked attributes/comments to see if this gates a `mod foo { ... }`.
            j = i + 1
            while j < n and attr_or_blank_re.match(lines[j]):
                j += 1
            if j < n and mod_decl_re.match(lines[j]):
                depth = 0
                k = j
                while k < n:
                    depth += lines[k].count("{") - lines[k].count("}")
                    k += 1
                    if depth <= 0:
                        break
                i = k
                continue
        prod += 1
        i += 1
    return prod


def check_spiti_host_rust_file_line_ceiling(root: pathlib.Path) -> list[str]:
    """Enforce a 900-line production code ceiling on Rust files in crates/spiti-host/src/."""
    src_root = root / "crates" / "spiti-host" / "src"
    if not src_root.is_dir():
        return []
    errors: list[str] = []
    for path in sorted(src_root.rglob("*.rs")):
        if path.name in ("tests.rs", "preview_tests.rs") or path.name.endswith("_tests.rs"):
            continue
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        prod_lines = _count_rust_prod_lines(lines)
        if prod_lines > SPITI_HOST_RUST_PROD_LINE_CEILING:
            rel = path.relative_to(root)
            errors.append(
                f"{rel}: [spiti-host-rust-file-line-ceiling] has {prod_lines} production lines "
                f"(ceiling: {SPITI_HOST_RUST_PROD_LINE_CEILING}). Extract a cohesive submodule "
                "instead of growing a monolith."
            )
    return errors


def check_spiti_host_no_carve_outs(root: pathlib.Path) -> list[str]:
    """Enforce removal of retired spiti-host behavioral carve-outs."""
    src_root = root / "crates" / "spiti-host" / "src"
    if not src_root.is_dir():
        return []
    errors: list[str] = []

    if (src_root / "guarded_edit.rs").exists():
        errors.append(
            "crates/spiti-host/src/guarded_edit.rs: [spiti-host-no-carve-outs] "
            "`guarded_edit.rs` is retired; route all note/property edits through `tree_edit`."
        )

    for path in sorted(src_root.rglob("*.rs")):
        text = path.read_text(encoding="utf-8", errors="replace")
        rel = path.relative_to(root)
        if "ControlRequest::Guarded" in text:
            errors.append(
                f"{rel}: [spiti-host-no-carve-outs] `ControlRequest::Guarded` is retired; "
                "use `ControlRequest::TreeEdit`."
            )
        if "forced_checked_targets" in text:
            errors.append(
                f"{rel}: [spiti-host-no-carve-outs] `forced_checked_targets` side-channel is "
                "retired; write `checked` frontmatter symmetrically instead."
            )

    protocol_rs = src_root / "control_socket" / "protocol.rs"
    if protocol_rs.is_file() and re.search(
        r"^\s*Guarded\s*\{",
        protocol_rs.read_text(encoding="utf-8", errors="replace"),
        re.MULTILINE,
    ):
        errors.append(
            "crates/spiti-host/src/control_socket/protocol.rs: [spiti-host-no-carve-outs] "
            "`ControlRequest::Guarded` variant is retired; use `ControlRequest::TreeEdit`."
        )

    read_json = src_root / "outline" / "read_json.rs"
    if read_json.is_file() and "is_read_field" in read_json.read_text(encoding="utf-8", errors="replace"):
        errors.append(
            "crates/spiti-host/src/outline/read_json.rs: [spiti-host-no-carve-outs] "
            "`is_read_field` blocklist is retired; nest note properties under `\"properties\"`."
        )

    write_tx_dir = src_root / "write_tx"
    if write_tx_dir.is_dir():
        for path in sorted(write_tx_dir.rglob("*.rs")):
            if "match_implicit_note_moves" in path.read_text(encoding="utf-8", errors="replace"):
                errors.append(
                    f"{path.relative_to(root)}: [spiti-host-no-carve-outs] implicit delete+create "
                    "rename heuristic is retired in `write_tx`; require explicit `move_to`."
                )

    handlers_dir = src_root / "control_socket"
    raw_group_err_re = re.compile(
        r'"(?:peer_unavailable|group_mismatch|group_not_found|group_ambiguous|no_groups_joined)"'
    )
    if handlers_dir.is_dir():
        for path in sorted(handlers_dir.glob("handlers_*.rs")):
            for line_no, line in enumerate(
                path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1
            ):
                if raw_group_err_re.search(line):
                    errors.append(
                        f"{path.relative_to(root)}:{line_no}: [spiti-host-no-carve-outs] "
                        "do not hardcode group-resolution wire error codes in handlers; "
                        "use `group_resolve_error_response`."
                    )

    workspace_ops = root / "crates" / "notes-peer" / "src" / "workspace_ops.rs"
    if workspace_ops.is_file():
        ws_text = workspace_ops.read_text(encoding="utf-8", errors="replace")
        if re.search(r"fn\s+plan_checked_sync_updates\s*\([^{]*forced_targets", ws_text, re.DOTALL):
            errors.append(
                "crates/notes-peer/src/workspace_ops.rs: [spiti-host-no-carve-outs] "
                "`forced_targets` parameter on `plan_checked_sync_updates` is retired."
            )

    return errors


def check_no_readme_special_casing(root: pathlib.Path) -> list[str]:
    """Forbid any README filename special-casing across Rust, Swift, Kotlin, Python, and JS/TS code."""
    errors: list[str] = []
    pattern = re.compile(
        r"readme"
        + r"\.md"
        + r"|\b(?:is_subfolder_readme|is_folder_readme|isFolderReadme|isReadme|folderReadmePath|ROOT_README|migrate_root_readme_if_needed)\b",
        re.IGNORECASE,
    )
    exts = {".rs", ".swift", ".kt", ".kts", ".py", ".ts", ".tsx", ".js", ".mjs", ".sh", ".json"}
    skip_dirs = {
        ".git",
        ".build",
        "build",
        "target",
        "node_modules",
        ".gradle",
        "bazel-bin",
        "bazel-out",
        "bazel-testlogs",
    }
    for top in ("crates", "apps", "plugins", "tools", "tests"):
        base = root / top
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix not in exts:
                continue
            if any(part in skip_dirs for part in path.parts):
                continue
            if path.name in ("check-ios-guardrails.py", "check-android-guardrails.py", "test_check_ios_guardrails.py", "test_android_guardrails.py"):
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
            if pattern.search(text):
                errors.append(
                    f"{path.relative_to(root)}: [no-readme-special-casing] "
                    "readme filename special-casing is retired; use ordinary note paths."
                )
    return errors


def check_no_sync_coordinator_store_reload(root: pathlib.Path) -> list[str]:
    """Ensure WorkspaceSyncCoordinator never triggers store.reload() or store.reconcileFolderAsync()."""
    coord_path = root / "apps" / "ios" / "Spiti" / "Store" / "WorkspaceSyncCoordinator.swift"
    if not coord_path.is_file():
        return []
    raw_text = coord_path.read_text(encoding="utf-8", errors="replace")
    stripped_lines = _strip_swift_comments_and_strings(raw_text).splitlines()
    forbidden_re = re.compile(r"\bstore\.(?:reload|reconcileFolderAsync)\s*\(")
    rel = coord_path.relative_to(root).as_posix()
    errors: list[str] = []
    for line_no, code in enumerate(stripped_lines, start=1):
        match = forbidden_re.search(code)
        if match:
            errors.append(
                f"{rel}:{line_no}: [no-sync-coordinator-store-reload] "
                f"WorkspaceSyncCoordinator must not call `{match.group(0)}...)`; "
                "move Vault mutations and reloads onto WorkspaceStore."
            )
    return errors


def check_spiti_host_layering(root: pathlib.Path) -> list[str]:
    """Ensure domain modules in crates/spiti-host do not depend on transport module control_socket."""
    src_root = root / "crates" / "spiti-host" / "src"
    if not src_root.is_dir():
        return []
    errors: list[str] = []
    forbidden_import_re = re.compile(r"\b(?:crate|super)::control_socket\b")
    for rel_name in ("workspace_peer.rs", "search_engine.rs"):
        path = src_root / rel_name
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for line_no, line in enumerate(text.splitlines(), start=1):
            if forbidden_import_re.search(line):
                rel = path.relative_to(root)
                errors.append(
                    f"{rel}:{line_no}: [spiti-host-layering] domain module must not import "
                    "transport module `control_socket`; place shared domain types in `workspace_peer`."
                )
    return errors


_SPITI_TOP_TYPE_DECL_RE = re.compile(
    r"^\s*(?:(?:public|internal|open|final|indirect)\s+)*"
    r"(?:class|struct|enum|protocol|actor|typealias)\s+([A-Z][A-Za-z0-9_]*)\b",
    re.MULTILINE,
)
_SPITI_TYPE_IDENT_RE = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\b")

# Enforced lower-layer DAG inside `apps/ios/Spiti/`:
# Each key is a folder whose Swift files may ONLY reference unique top-level types from its allowed folders.
_SPITI_FOLDER_ALLOWED_DEPS: dict[str, set[str]] = {
    "Store": {"Store"},
    "Bridges": {"Store", "Bridges"},
    "Extensions": {"Store", "Bridges", "Extensions"},
    "Mac": {"Store", "Mac"},
}
# Folders that must never depend upward on the `App` composition root.
_SPITI_FOLDERS_FORBIDDING_APP: set[str] = {
    "Store",
    "Bridges",
    "Extensions",
    "Mac",
    "Commands",
    "Editor",
    "Features",
    "Launcher",
    "Shell",
}


def check_spiti_folder_layer_dag(root: pathlib.Path) -> list[str]:
    """Prevent cycle regrowth across Spiti's decoupled lower-layer folders (Store, Bridges, Extensions, Mac, App)."""
    spiti_dir = root / "apps" / "ios" / "Spiti"
    if not spiti_dir.is_dir():
        return []

    files_by_folder: list[tuple[str, pathlib.Path, str]] = []
    type_owners: dict[str, set[str]] = {}
    for path in sorted(spiti_dir.rglob("*.swift")):
        rel_parts = path.relative_to(spiti_dir).parts
        if len(rel_parts) < 2:
            continue
        folder = rel_parts[0]
        raw = path.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_comments_and_strings(raw)
        files_by_folder.append((folder, path, cleaned))
        for m in _SPITI_TOP_TYPE_DECL_RE.finditer(cleaned):
            type_owners.setdefault(m.group(1), set()).add(folder)

    unique_owner: dict[str, str] = {
        name: next(iter(owners))
        for name, owners in type_owners.items()
        if len(owners) == 1
    }

    errors: list[str] = []
    for folder, path, cleaned in files_by_folder:
        allowed = _SPITI_FOLDER_ALLOWED_DEPS.get(folder)
        forbid_app = folder in _SPITI_FOLDERS_FORBIDDING_APP
        if allowed is None and not forbid_app:
            continue
        imported_modules = set(re.findall(r"^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)", cleaned, re.MULTILINE))
        reported: set[tuple[str, str]] = set()
        for line_no, line in enumerate(cleaned.splitlines(), start=1):
            for m in _SPITI_TYPE_IDENT_RE.finditer(line):
                ident = m.group(1)
                start = m.start(1)
                # Ignore explicitly module-qualified `ExternalModule.TypeName` references.
                if start >= 2 and line[start - 1] == ".":
                    q_start = start - 1
                    while q_start > 0 and (line[q_start - 1].isalnum() or line[q_start - 1] == "_"):
                        q_start -= 1
                    qualifier = line[q_start : start - 1]
                    if qualifier in imported_modules:
                        continue
                owner = unique_owner.get(ident)
                if owner is None or owner == folder:
                    continue
                if allowed is not None and owner not in allowed:
                    key = (owner, ident)
                    if key not in reported:
                        reported.add(key)
                        rel = path.relative_to(root)
                        errors.append(
                            f"{rel}:{line_no}: [spiti-folder-layer-dag] `Spiti/{folder}` must not depend on "
                            f"`{ident}` from `Spiti/{owner}` (allowed: {sorted(allowed)}). "
                            "Keep lower layers acyclic via SpitiCore value types or composition-root closures in SpitiApp."
                        )
                elif forbid_app and owner == "App":
                    key = (owner, ident)
                    if key not in reported:
                        reported.add(key)
                        rel = path.relative_to(root)
                        errors.append(
                            f"{rel}:{line_no}: [spiti-folder-layer-dag] `Spiti/{folder}` must not depend upward on "
                            f"`{ident}` from `Spiti/App`. Wire app-level hooks from `SpitiApp.swift` instead."
                        )
    return errors


def main(argv: list[str]) -> int:
    args = argv[1:]
    inventory_mode = False
    diff_hazards_base: str | None = None
    filtered: list[str] = []
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg == "--structural-inventory":
            inventory_mode = True
            idx += 1
        elif arg == "--diff-hazards":
            if idx + 1 < len(args) and not args[idx + 1].startswith("-"):
                diff_hazards_base = args[idx + 1]
                idx += 2
            else:
                diff_hazards_base = "origin/master"
                idx += 1
        else:
            filtered.append(arg)
            idx += 1

    root = pathlib.Path(filtered[0]).resolve() if filtered else ROOT
    if inventory_mode:
        return print_structural_inventory(root)
    if diff_hazards_base is not None:
        return print_diff_hazards(root, diff_hazards_base)
    errors = (
        check_swift_files(root)
        + check_no_animation_timelineview(root)
        + check_performance_guardrails(root)
        + check_accent_color_guardrail(root)
        + check_architecture_guardrails(root)
        + check_pbxproj_sync(root)
        + check_no_tracked_bytecode(root)
        + check_no_saved_view_terminology(root)
        + check_no_duplicate_workspace_link_routing(root)
        + check_no_uniffi_error_message_field(root)
        + check_no_scrollview_scaleeffect_zoom(root)
        + check_no_hardcoded_frontmatter_property_kinds(root)
        + check_no_insert_actions_in_note_overflow(root)
        + check_no_dynamic_properties_menu_label(root)
        + check_no_unconditional_note_sort_section(root)
        + check_no_ax_frontmost_ipc_in_perf_drivers(root)
        + check_no_cli_member_presence_or_v1_only_commit_msg(root)
        + check_no_hardcoded_plugin_ids_in_core(root)
        + check_plugin_host_perf_and_isolation(root)
        + check_workspace_store_published_ratchet(root)
        + check_swift_file_line_ceiling(root)
        + check_spiti_host_rust_file_line_ceiling(root)
        + check_spiti_host_layering(root)
        + check_spiti_host_no_carve_outs(root)
        + check_no_readme_special_casing(root)
        + check_big_o_perf_heuristics(root)
        + check_no_unannotated_timers_or_sleeps(root)
        + check_no_composite_command_ui_jargon(root)
        + check_no_deleted_code_tombstone_tests(root)
        + check_no_manual_spiti_uri_codec(root)
        + check_no_deleted_omnibar_placement_abstractions(root)
        + check_json_decoding_boundaries(root)
        + check_placement_vocabulary_sync(root)
        + check_no_sync_coordinator_store_reload(root)
        + check_spiti_folder_layer_dag(root)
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
