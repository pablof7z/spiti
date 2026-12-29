#!/usr/bin/env python3
"""Static architecture and security guardrails for Spiti+ Android.

Mirrors apps/ios/scripts/check-ios-guardrails.py so compatibility and privacy
invariants stay enforced in CI and locally.
"""

from __future__ import annotations

import pathlib
import re
import subprocess
import sys

REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "tools"))
from plugin_manifest import android_ui_plugins, parse_manifest

ANDROID_ROOT = REPO_ROOT / "apps" / "android"
MANIFEST_PATH = ANDROID_ROOT / "app" / "src" / "main" / "AndroidManifest.xml"
DATA_EXTRACTION_RULES = ANDROID_ROOT / "app" / "src" / "main" / "res" / "xml" / "data_extraction_rules.xml"
BUILD_SCRIPT = ANDROID_ROOT / "scripts" / "build-notes-peer.sh"
JNI_LIBS_DIR = ANDROID_ROOT / "core-peer" / "src" / "main" / "jniLibs"


def plugin_source_roots(root: pathlib.Path) -> list[pathlib.Path]:
    plugins = parse_manifest(root / "plugins.yaml")
    return [root / plugin["android_gradle_dir"] for plugin in android_ui_plugins(plugins)]


def iter_kotlin_files(*sources: pathlib.Path, include_tests: bool = False) -> list[pathlib.Path]:
    if not sources:
        sources = (ANDROID_ROOT, *plugin_source_roots(REPO_ROOT))
    excluded_parts = {"build"} if include_tests else {"build", "test", "androidTest"}
    return sorted({
        path
        for source in sources
        for path in source.rglob("*.kt")
        if excluded_parts.isdisjoint(path.relative_to(source).parts)
    })


def check_manifest_backup(errors: list[str]) -> None:
    if not MANIFEST_PATH.exists():
        errors.append(f"[allow-backup] Missing {MANIFEST_PATH.relative_to(REPO_ROOT)}")
        return
    text = MANIFEST_PATH.read_text(encoding="utf-8")
    if 'android:allowBackup="false"' not in text:
        errors.append("[allow-backup] AndroidManifest.xml must declare android:allowBackup=\"false\"")
    if not DATA_EXTRACTION_RULES.exists():
        errors.append(f"[allow-backup] Missing {DATA_EXTRACTION_RULES.relative_to(REPO_ROOT)}")


def check_single_hashtag_parser(errors: list[str]) -> None:
    for kt in iter_kotlin_files(ANDROID_ROOT / "app/src/main", *plugin_source_roots(REPO_ROOT)):
        text = kt.read_text(encoding="utf-8")
        if re.search(r"Regex\s*\([^)]*#\[", text) or re.search(r"\\p\{L\}\\p\{N\}", text):
            errors.append(
                f"[single-hashtag-parser] {kt.relative_to(REPO_ROOT)} defines an ad-hoc hashtag regex; "
                "use WorkspaceHashtags.spans(in:) from :core-domain instead"
            )


def check_auto_hide_properties_source(errors: list[str]) -> None:
    for kt in iter_kotlin_files():
        text = kt.read_text(encoding="utf-8")
        if "auto_hide_properties" in text and "SettingsNode" in text:
            errors.append(
                f"[auto-hide-in-household-json] {kt.relative_to(REPO_ROOT)} references auto_hide_properties "
                "with SettingsNode; read/write it exclusively via LocalNotes.autoHideProperties() / setAutoHideProperties()"
            )


def check_jnilibs_only_notes_peer(errors: list[str]) -> None:
    if JNI_LIBS_DIR.exists():
        for so_file in JNI_LIBS_DIR.rglob("*.so"):
            if so_file.name != "libnotes_peer.so":
                errors.append(
                    f"[jnilibs-clean] Unexpected shared library {so_file.relative_to(REPO_ROOT)}; "
                    "only libnotes_peer.so may be packaged"
                )
    if BUILD_SCRIPT.exists():
        text = BUILD_SCRIPT.read_text(encoding="utf-8")
        if "libnotes_peer.so" not in text:
            errors.append("[jnilibs-clean] build-notes-peer.sh must explicitly copy only libnotes_peer.so")


def check_sync_coordinator_interrupts(errors: list[str]) -> None:
    coord = ANDROID_ROOT / "core-peer" / "src" / "main" / "kotlin" / "io" / "f7z" / "spiti" / "peer" / "WorkspaceSyncCoordinator.kt"
    if not coord.exists():
        return
    text = coord.read_text(encoding="utf-8")
    if "waitForSyncChange" in text and "interruptSyncWait" not in text:
        errors.append("[uniffi-interrupt-on-cancel] WorkspaceSyncCoordinator.kt awaits waitForSyncChange without calling interruptSyncWait()")
    if "waitForPresenceChange" in text and "interruptPresenceWait" not in text:
        errors.append("[uniffi-interrupt-on-cancel] WorkspaceSyncCoordinator.kt awaits waitForPresenceChange without calling interruptPresenceWait()")


def check_no_secret_logging(errors: list[str]) -> None:
    secret_log = re.compile(r"Log\.(v|d|i|w|e)\s*\([^)]*(X-Spiti-Signature|signAgentAuth|textDelta|markdown)", re.IGNORECASE)
    for kt in iter_kotlin_files():
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            if secret_log.search(line):
                errors.append(
                    f"[privacy-no-secret-log] {kt.relative_to(REPO_ROOT)}:{idx} may log sensitive signatures or note/chat bodies"
                )


def check_no_unicode_character_class_flag(errors: list[str]) -> None:
    for kt in iter_kotlin_files():
        text = kt.read_text(encoding="utf-8")
        if "UNICODE_CHARACTER_CLASS" in text:
            errors.append(
                f"[art-regex-compat] {kt.relative_to(REPO_ROOT)} uses Pattern.UNICODE_CHARACTER_CLASS, "
                "which throws IllegalArgumentException on Android ART; use explicit \\p{Z}/\\p{L}/\\p{N} classes instead"
            )


def check_no_deleted_subsystems(errors: list[str]) -> None:
    rules = [
        (
            "no-deleted-calendar-subsystems",
            re.compile(r"\b(?:CalendarEventCreation\w*|CalendarEventDraft|CalendarEventDragMath|WeekCalendarPane|CalendarViewLayout\.WEEK)\b"),
            "Calendar was trimmed to Month + Agenda without in-calendar event creation (ef356f23); do not re-introduce Week view or CalendarEventCreation",
        ),
        (
            "no-deleted-editor-modes",
            re.compile(r"\b(?:EditorInteractionMode|EditorMode)\b"),
            "Spiti+ uses an always-live editor (7f539ed3); do not re-introduce EditorMode or EditorInteractionMode",
        ),
        (
            "no-per-group-plugin-enablement",
            re.compile(
                r"\b(?:enabledInGroup|enabledPluginIds|enabledUIPlugins|PluginGroupConfig|FfiUnavailableReason|PluginDefaultSettingsView)\b"
                r"|Enable\s+(?:[A-Za-z0-9_$ ]+\s+)?in\s+[Tt]his\s+Group"
            ),
            "Compiled plugins are active app-wide (55eab5cd); do not re-introduce per-group enablement toggles, FfiUnavailableReason, or PluginDefaultSettingsView",
        ),
        (
            "no-duplicate-nostr-plugin-settings",
            re.compile(r"Device Nostr Connection|set in Settings → Nostr"),
            "Nostr relay and signing key configuration belongs exclusively in Settings → Nostr; do not duplicate Nostr summaries inside plugin Settings views",
        ),
    ]
    for kt in iter_kotlin_files():
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            code = line.split("//", 1)[0]
            for rule, pattern, guidance in rules:
                if pattern.search(code):
                    errors.append(f"[{rule}] {kt.relative_to(REPO_ROOT)}:{idx}: {guidance}")


def check_no_note_lock_mode(errors: list[str]) -> None:
    lock_re = re.compile(
        r"\b(?:isLocked|lockedBy|settingLocked|canBeUnlocked)\b|EditorInteractionMode\.Locked|\"(?:locked_by|locked by|note-locked-badge|changes-locked-notice|page-settings-lock-toggle|Lock Page|Lock Note)\""
    )
    for kt in iter_kotlin_files():
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            code = line.split("//", 1)[0]
            if lock_re.search(code):
                errors.append(
                    f"[no-note-lock-mode] {kt.relative_to(REPO_ROOT)}:{idx} references removed note/path lock mode; "
                    "lock mode was deleted as YAGNI (2fe95a5)"
                )


def check_no_new_legacy_compat(errors: list[str]) -> None:
    legacy_re = re.compile(r"\blegacy[a-z0-9_]*|backward[s]?[-_ ]?compat|compat[-_ ]?shim", re.IGNORECASE)
    ceilings: dict[str, int] = {
        "apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt": 4,
    }
    seen_files: set[str] = set()
    for kt in iter_kotlin_files(include_tests=True):
        rel = kt.relative_to(REPO_ROOT).as_posix()
        seen_files.add(rel)
        hits = [
            idx
            for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1)
            if legacy_re.search(line)
        ]
        ceiling = ceilings.get(rel, 0)
        if len(hits) > ceiling:
            errors.append(
                f"[no-new-legacy-compat] {rel}:{hits[-1]} has {len(hits)} legacy/backwards-compat reference(s) "
                f"(ceiling {ceiling}); Spiti+ has ZERO backwards compatibility — migrate callers and delete shims instead"
            )
        elif len(hits) < ceiling:
            errors.append(
                f"[no-new-legacy-compat] {rel}: Ratchet slack: lower ceiling for {rel} from {ceiling} to {len(hits)}"
            )
    for rel, ceiling in sorted(ceilings.items()):
        if rel not in seen_files:
            errors.append(
                f"[no-new-legacy-compat] {rel}: Ratchet slack: lower ceiling for {rel} from {ceiling} to 0"
            )


def check_path_layer_guardrails(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    deleted_readme_re = re.compile(
        r"readme"
        + r"\.md"
        + r"|\b(?:ROOT_README|folderReadmePath|isFolderReadme|isReadme)\b",
        re.IGNORECASE,
    )
    remove_md_re = re.compile(r"\.removeSuffix\(\s*\"\.md\"\s*\)")
    path_owner = root / "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/workspace/WorkspacePath.kt"
    for kt in iter_kotlin_files(root / "apps/android", *plugin_source_roots(root)):
        rel = kt.relative_to(root).as_posix()
        lines = kt.read_text(encoding="utf-8").splitlines()
        for idx, line in enumerate(lines):
            code = line.split("//", 1)[0]
            if deleted_readme_re.search(code):
                errors.append(
                    f"[no-readme-special-casing] {rel}:{idx + 1}: folder index special-casing was removed; "
                    "treat every note path uniformly through WorkspacePath.Catalog"
                )
            if kt == path_owner:
                continue
            if remove_md_re.search(code):
                errors.append(
                    f"[no-manual-md-stripping] {rel}:{idx + 1}: do not manually strip '.md' via .removeSuffix(\".md\"); "
                    "use WorkspacePath.stripMarkdownExtension(...) or WorkspacePath.wikilinkTarget(...) instead"
                )
            elif ".dropLast(" in code:
                window = "\n".join(lines[max(0, idx - 2) : min(len(lines), idx + 2)])
                if '.endsWith(".md"' in window or '.dropLast(".md".length)' in code:
                    errors.append(
                        f"[no-manual-md-stripping] {rel}:{idx + 1}: do not manually strip '.md' via .endsWith(\".md\") + .dropLast(...); "
                        "use WorkspacePath.stripMarkdownExtension(...) or WorkspacePath.Catalog instead"
                    )


def check_no_deleted_attached_views(errors: list[str]) -> None:
    deleted_re = re.compile(r"\bSavedViewDest\b|personal-views\.json")
    for kt in iter_kotlin_files():
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            if deleted_re.search(line):
                errors.append(
                    f"[no-deleted-attached-views] {kt.relative_to(REPO_ROOT)}:{idx} references removed attached-view storage/routing "
                    "(deleted in e98cb43); use file-backed spiti-view notes instead"
                )


def check_no_frontmatter_filesystem_metadata(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    forbidden_everywhere_re = re.compile(
        r"\b(?:settingCreatedAt|withCreationMetadata|createdAtString|formatCreatedAtISO|PERSON_CREATED_BY|CREATED_BY)\b"
        r"|settingProperty\s*\(\s*(?:key\s*=\s*)?\"(?:created_at|created_by|Created by|created by|updated_at|updated_by|Updated by|updated by)\""
        r"|(?:created_at|Created by|created_by|updated_at|updated_by):\s"
    )
    created_by_label_re = re.compile(r"\"Created by\"")
    for kt in iter_kotlin_files(root / "apps/android", *plugin_source_roots(root)):
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            code = line.split("//", 1)[0]
            if forbidden_everywhere_re.search(code) or (
                kt.name != "PathMetadata.kt" and created_by_label_re.search(code)
            ):
                errors.append(
                    f"[no-frontmatter-filesystem-metadata] {kt.relative_to(root)}:{idx} stamps or models filesystem-like metadata in YAML frontmatter "
                    "(removed in 1f5471e, d4a7667); read PeerNote.createdAtMs / updatedAtMs / createdBy* / updatedBy* from Loro instead"
                )


def check_no_legacy_view_debt(errors: list[str]) -> None:
    rules = [
        (
            "no-legacy-shims",
            re.compile(r"\b(?:FilterDateValueSerializer|FilterValueSerializer|FilterNodeSerializer|FilterFieldSerializer|LegacyKeys|LegacyNode)\b"),
            "do not add or keep legacy _0 or Legacy* decode shims; use canonical ViewQueryWire instead",
        ),
        (
            "no-legacy-view-concepts",
            re.compile(r"(?i)\bsaved[-_ ]?views?\b|\b(?:SavedView\w*|AttachedViewSpec|SavedViewOverlay|attachedViewId|PersonalViewsStore|SavedViewDest|SavedViewScope|DEFAULT_TODOS_PATH|DEFAULT_CALENDAR_PATH|DEFAULT_CONTACTS_PATH)\b"),
            "views are ordinary notes at paths (type: view), never 'Saved Views' or attached overlays; use 'View' / 'Views', WorkspaceView, ViewDocument, ViewEvaluator, and WorkspaceDestination.Note(path)",
        ),
        (
            "no-adhoc-view-path-normalization",
            re.compile(r"\bnormalizedViewPath\b"),
            "do not normalize view paths with ad-hoc .md appending; resolve paths through WorkspacePath.Catalog instead",
        ),
    ]
    for kt in iter_kotlin_files():
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            for rule, pattern, guidance in rules:
                if pattern.search(line):
                    errors.append(f"[{rule}] {kt.relative_to(REPO_ROOT)}:{idx}: {guidance}")


def check_no_saved_view_terminology(errors: list[str]) -> None:
    pattern = re.compile(r"(?i)\bsaved[-_ ]?views?\b")
    for kt in iter_kotlin_files(include_tests=True):
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            if pattern.search(line):
                errors.append(
                    f"[no-saved-view-terminology] {kt.relative_to(REPO_ROOT)}:{idx}: "
                    "call them 'View' / 'Views' (ordinary type: view notes), never 'Saved View' or 'saved-view-*'"
                )


def check_no_uniffi_error_message_field(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    crates_dir = root / "crates"
    if not crates_dir.is_dir():
        return
    derive_re = re.compile(r"#\[derive\([^\]]*uniffi::Error[^\]]*\)\]")
    enum_re = re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?enum\s+(\w+)")
    message_field_re = re.compile(r"\bmessage\s*:")

    for rs_path in sorted(crates_dir.rglob("*.rs")):
        rel = rs_path.relative_to(root).as_posix()
        lines = rs_path.read_text(encoding="utf-8", errors="replace").splitlines()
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
                errors.append(
                    f"[no-uniffi-error-message-field] {rel}:{lineno}: "
                    f"do not name a field 'message' in #[derive(uniffi::Error)] enum {enum_name}; "
                    "Kotlin UniFFI collides with java.lang.Throwable.message. Use 'detail: String' instead"
                )
            if brace_depth <= 0:
                in_error_enum = False


def check_plugin_registry_sync(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    sync_script = root / "tools" / "sync-plugins.py"
    if not sync_script.is_file():
        return
    res = subprocess.run(
        [sys.executable, str(sync_script), "--check"],
        cwd=str(root),
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or "").strip()
        errors.append(
            f"[plugin-registry-sync] Generated plugin files are out of sync with plugins.yaml: {detail}"
        )


def check_no_manual_spiti_uri_codec(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    forbidden_re = re.compile(
        r'"(?:spiti://[^"]*|https://notes\.f7z\.io/(?:invite|pair)[^"]*|#(?:peer|pair)\.[^"]*)"|\bLOCAL_GROUP_TOKEN\b'
    )
    allowed_paths = {
        "apps/android/app/src/main/kotlin/io/f7z/spiti/ui/onboarding/OnboardingScreen.kt",
    }
    for kt in iter_kotlin_files(root / "apps/android", *plugin_source_roots(root)):
        rel = kt.relative_to(root).as_posix()
        if rel in allowed_paths:
            continue
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            code = line.split("//", 1)[0]
            if forbidden_re.search(code):
                errors.append(
                    f"[no-manual-spiti-uri-codec] {rel}:{idx}: do not hand-parse or hand-format spiti:// or "
                    "notes.f7z.io/{invite,pair} URIs in Kotlin; delegate to SpitiDeepLinkCodec / SpitiDeepLinkNativeCodec"
                )


def check_no_deleted_omnibar_placement_abstractions(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    banned_patterns: list[tuple[re.Pattern[str], str]] = [
        (re.compile(r"\bOpenDisposition\b"), "OpenDisposition"),
        (re.compile(r"\bPanePlacement\b"), "PanePlacement"),
        (re.compile(r"\bCommandParameterID\s*\.\s*SPLIT_SIZE\b"), "CommandParameterID.SPLIT_SIZE"),
        (re.compile(r"\bLauncherTarget\s*\.\s*Preset\b"), "LauncherTarget.Preset"),
        (re.compile(r"\bLauncherPreset\b"), "LauncherPreset"),
    ]
    for kt in iter_kotlin_files(root / "apps" / "android", *plugin_source_roots(root), include_tests=True):
        rel = kt.relative_to(root).as_posix()
        for idx, line in enumerate(kt.read_text(encoding="utf-8").splitlines(), start=1):
            code = line.split("//", 1)[0]
            for pattern, symbol in banned_patterns:
                if pattern.search(code):
                    errors.append(
                        f"[no-deleted-omnibar-placement-abstractions] {rel}:{idx}: "
                        f"deleted Omnibar/placement abstraction `{symbol}` must not be re-introduced; "
                        "use generated `Disposition` and unified `LauncherTarget.Command` instead"
                    )


def check_placement_vocabulary_sync(errors: list[str], root: pathlib.Path = REPO_ROOT) -> None:
    gen_script = root / "tools" / "gen_placement_vocabulary.py"
    if not gen_script.is_file():
        return
    res = subprocess.run(
        [sys.executable, str(gen_script), "--check", "--root", str(root)],
        cwd=str(root),
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or "").strip()
        errors.append(f"[placement-vocabulary-sync] {detail}")


def main() -> int:
    errors: list[str] = []
    check_manifest_backup(errors)
    check_single_hashtag_parser(errors)
    check_auto_hide_properties_source(errors)
    check_jnilibs_only_notes_peer(errors)
    check_sync_coordinator_interrupts(errors)
    check_no_secret_logging(errors)
    check_no_unicode_character_class_flag(errors)
    check_no_note_lock_mode(errors)
    check_no_deleted_subsystems(errors)
    check_no_new_legacy_compat(errors)
    check_no_deleted_attached_views(errors)
    check_no_frontmatter_filesystem_metadata(errors)
    check_no_legacy_view_debt(errors)
    check_no_saved_view_terminology(errors)
    check_path_layer_guardrails(errors)
    check_no_uniffi_error_message_field(errors)
    check_plugin_registry_sync(errors)
    check_no_manual_spiti_uri_codec(errors)
    check_no_deleted_omnibar_placement_abstractions(errors)
    check_placement_vocabulary_sync(errors)

    if errors:
        print("Android guardrails FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("Android guardrails OK.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
