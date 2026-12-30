#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
PROJECT_PATH="$REPO_ROOT/apps/ios/Spiti.xcodeproj"
GUARDRAILS_SCRIPT="$REPO_ROOT/apps/ios/scripts/check-ios-guardrails.py"
XCODE_VERIFY="$REPO_ROOT/tools/xcode-verify"
NOTES_PEER_PKG="$REPO_ROOT/build/notes-peer/NotesPeer/Package.swift"

OLD_SCRATCH_DERIVED_DATA="/tmp/verify-spiti-dd"
EVIDENCE_ROOT="${VERIFY_SPITI_EVIDENCE_ROOT:-/tmp/verify-spiti-evidence}"
SCRATCH_GLOB="/tmp/verify-spiti-scratch-*"
LIVE_CONTAINER="$HOME/Library/Containers/app.pfer.spiti"

usage() {
  cat <<'EOF'
Usage: verify-spiti.sh <command> [options]

Commands:
  doctor
      Read-only environment and repo check (guardrails, NotesPeer, Xcode, simulator).
  drive <feature> [--platform ios|mac] [--config Debug|Release] [--simulator-id <UUID>] [--evidence-dir <path>]
      Run the mapped verification suite for <feature> and write durable evidence.
      Mac app runs use the current checkout and the Mac where you start the command.
      For local iOS review on M3, hold the lease in m1-simulator-tests/SKILL.md.
  snapshot-db <source-sqlite> [dest-dir]
      Create an isolated read-only SQLite backup (never modifies the live Spiti container).
  cleanup
      Remove scratch derived data (/tmp/verify-spiti-dd) and temporary scratch dirs.
      Never deletes evidence under /tmp/verify-spiti-evidence/.
EOF
  printf '\nFeatures for drive:\n'
  list_drive_features
}

is_m3_host() {
  PYTHONPATH="$REPO_ROOT/tools" python3 -c 'from _host_admission import is_m3_host; raise SystemExit(0 if is_m3_host(None) else 1)'
}

resolve_simulator_id() {
  local requested="${1:-}"
  local shared_m3_review="${2:-0}"
  if [[ -n "$requested" && "$shared_m3_review" == 0 ]]; then
    printf '%s\n' "$requested"
    return 0
  fi
  python3 - "$requested" "$shared_m3_review" <<'PYTHON'
import json, subprocess, sys

requested_id, shared_m3_review = sys.argv[1:]
raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
data = json.loads(raw)
devices = data.get("devices", {})

if shared_m3_review == "1":
    # The M3 interactive review policy in m1-simulator-tests/SKILL.md owns these names.
    shared_names = {"M3 Shared Review iPhone", "M3 Shared Review iPad"}
    matches = []
    for runtime, simulators in devices.items():
        if "iOS" not in runtime:
            continue
        for simulator in simulators:
            udid = simulator.get("udid")
            name = simulator.get("name")
            if not udid or not simulator.get("isAvailable", True) or name not in shared_names:
                continue
            if requested_id:
                if udid.lower() == requested_id.lower():
                    matches.append(udid)
            elif name == "M3 Shared Review iPhone":
                matches.append(udid)
    if len(matches) != 1:
        print(
            "No unique shared M3 simulator matched. Resolve an exact shared device name using "
            "~/.agents/skills/m1-simulator-tests/SKILL.md, or route the test to M1.",
            file=sys.stderr,
        )
        sys.exit(2)
    print(matches[0])
    sys.exit(0)

booted_ios26 = []
avail_ios26 = []
booted_any = []
avail_any = []

for runtime, dev_list in devices.items():
    if "iOS" not in runtime:
        continue
    is_26 = "iOS-26" in runtime
    for d in dev_list:
        if not d.get("isAvailable", True):
            continue
        name = d.get("name", "")
        udid = d.get("udid", "")
        state = d.get("state", "")
        # Prefer iPhone / non-iPad unless none exist
        is_ipad = "iPad" in name
        score = (1 if is_ipad else 0, name)
        if state == "Booted":
            (booted_ios26 if is_26 else booted_any).append((score, udid, name, runtime))
        else:
            (avail_ios26 if is_26 else avail_any).append((score, udid, name, runtime))

for bucket in (booted_ios26, avail_ios26, booted_any, avail_any):
    if bucket:
        bucket.sort(key=lambda x: x[0])
        print(bucket[0][1])
        sys.exit(0)

sys.exit(1)
PYTHON
}

check_legacy_compat() {
  local log_file="${1:-}"
  python3 - "$REPO_ROOT" "$log_file" <<'PY'
import json, pathlib, re, subprocess, sys

repo_root = pathlib.Path(sys.argv[1])
log_file = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] else None

SOURCE_ROOTS = ("apps/ios/Spiti", "apps/android", "crates", "apps/backend")
SKIP_DIRS = {"build", ".build", "target", ".gradle", ".swiftpm", "node_modules", ".git"}
SOURCE_EXTS = {".swift", ".kt", ".kts", ".rs", ".c", ".h", ".m", ".mm", ".java"}
PATTERN = re.compile(r"\blegacy[a-z0-9_]*|backward[s]?[-_ ]?compat|compat[-_ ]?shim", re.IGNORECASE)

def is_scanned_path(rel_str: str) -> bool:
    parts = pathlib.PurePosixPath(rel_str).parts
    if not any(rel_str == root or rel_str.startswith(root + "/") for root in SOURCE_ROOTS):
        return False
    if any(p in SKIP_DIRS for p in parts):
        return False
    return pathlib.PurePosixPath(rel_str).suffix.lower() in SOURCE_EXTS

existing_hits = []
by_file = {}
for root in SOURCE_ROOTS:
    root_path = repo_root / root
    if not root_path.exists():
        continue
    for path in sorted(root_path.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(repo_root).as_posix()
        if not is_scanned_path(rel):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            if PATTERN.search(line):
                entry = f"{rel}:{lineno}: {line.strip()}"
                existing_hits.append(entry)
                by_file[rel] = by_file.get(rel, 0) + 1

def scan_diff_output(diff_text: str) -> list[str]:
    hits = []
    current_file = None
    for line in diff_text.splitlines():
        if line.startswith("+++ b/"):
            current_file = line[6:]
            continue
        if line.startswith("+++ "):
            current_file = None
            continue
        if not current_file or not is_scanned_path(current_file):
            continue
        if line.startswith("+") and not line.startswith("+++"):
            content = line[1:]
            if PATTERN.search(content):
                hits.append(f"{current_file}: +{content.strip()}")
    return hits

new_diff_hits = []
seen = set()

def run_git(args):
    p = subprocess.run(["git", "-C", str(repo_root), *args], capture_output=True, text=True)
    return p.stdout if p.returncode == 0 else ""

# 1) Commits on current branch ahead of origin/master
if subprocess.run(["git", "-C", str(repo_root), "rev-parse", "--verify", "origin/master"], capture_output=True).returncode == 0:
    branch_diff = run_git(["diff", "-U0", "origin/master...HEAD", "--", *SOURCE_ROOTS])
    for hit in scan_diff_output(branch_diff):
        if hit not in seen:
            seen.add(hit)
            new_diff_hits.append(hit)

# 2) Staged and unstaged working tree changes against HEAD
wt_diff = run_git(["diff", "-U0", "HEAD", "--", *SOURCE_ROOTS])
for hit in scan_diff_output(wt_diff):
    if hit not in seen:
        seen.add(hit)
        new_diff_hits.append(hit)

# 3) Untracked source files
untracked = run_git(["ls-files", "--others", "--exclude-standard", "--", *SOURCE_ROOTS])
for rel in untracked.splitlines():
    rel = rel.strip()
    if not rel or not is_scanned_path(rel):
        continue
    p = repo_root / rel
    if not p.is_file():
        continue
    try:
        text = p.read_text(encoding="utf-8", errors="replace")
    except OSError:
        continue
    for lineno, line in enumerate(text.splitlines(), 1):
        if PATTERN.search(line):
            hit = f"{rel}:{lineno}: +{line.strip()}"
            if hit not in seen:
                seen.add(hit)
                new_diff_hits.append(hit)

lines = [
    f"legacy_compat_existing_hits={len(existing_hits)}",
    f"legacy_compat_new_diff_hits={len(new_diff_hits)}",
]
if new_diff_hits:
    lines.append("")
    lines.append("=== NEW LEGACY / BACKWARDS-COMPAT CODE IN DIFF (HARD FAIL) ===")
    lines.extend(new_diff_hits)
if existing_hits:
    lines.append("")
    lines.append("=== EXISTING LEGACY / BACKWARDS-COMPAT REFERENCES (IMMEDIATE CLEANUP REQUIRED) ===")
    for rel, count in sorted(by_file.items(), key=lambda kv: (-kv[1], kv[0])):
        lines.append(f"  {count:3d}  {rel}")
    lines.append("")
    lines.extend(existing_hits)

report = "\n".join(lines) + "\n"
if log_file is not None:
    log_file.write_text(report, encoding="utf-8")

print(json.dumps({
    "existing_hits": len(existing_hits),
    "existing_files": len(by_file),
    "top_files": sorted(by_file.items(), key=lambda kv: (-kv[1], kv[0]))[:8],
    "new_diff_hits": len(new_diff_hits),
    "new_diff_samples": new_diff_hits[:10],
}))
PY
}

cmd_doctor() {
  local failures=0
  echo "=== verify-spiti doctor ==="
  echo "Repo root: $REPO_ROOT"

  if [[ -d "$PROJECT_PATH" ]]; then
    echo "[OK] Xcode project: $PROJECT_PATH"
  else
    echo "[FAIL] Missing Xcode project: $PROJECT_PATH (run: xcodegen generate --spec apps/ios/project.yml)"
    failures=$((failures + 1))
  fi

  if [[ -f "$NOTES_PEER_PKG" ]]; then
    echo "[OK] NotesPeer package: $NOTES_PEER_PKG"
  else
    echo "[FAIL] Missing NotesPeer package: $NOTES_PEER_PKG"
    echo "       Build with: apps/ios/scripts/build-notes-peer.sh (or symlink build/notes-peer from primary checkout)"
    failures=$((failures + 1))
  fi

  if xcodebuild -version >/dev/null 2>&1; then
    local xb_ver
    xb_ver="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
    echo "[OK] $xb_ver"
  else
    echo "[FAIL] xcodebuild not available"
    failures=$((failures + 1))
  fi

  local sim_id=""
  if sim_id="$(resolve_simulator_id "")"; then
    echo "[OK] iOS Simulator available: $sim_id"
  else
    echo "[FAIL] No available iOS Simulator found via xcrun simctl"
    failures=$((failures + 1))
  fi

  echo "[OK] Mac Catalyst host: $(sw_vers -productName) $(sw_vers -productVersion) ($(uname -m))"

  if [[ "$EVIDENCE_ROOT" == "$LIVE_CONTAINER"* ]]; then
    echo "[FAIL] Verification paths must never point into live container $LIVE_CONTAINER"
    failures=$((failures + 1))
  else
    echo "[OK] Evidence root: $EVIDENCE_ROOT (outside the live container)"
  fi

  if python3 "$GUARDRAILS_SCRIPT" "$REPO_ROOT"; then
    echo "[OK] iOS guardrails passed"
  else
    echo "[FAIL] iOS guardrails failed"
    failures=$((failures + 1))
  fi

  local legacy_json legacy_existing legacy_files legacy_new
  legacy_json="$(check_legacy_compat)"
  legacy_existing="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["existing_hits"])' "$legacy_json")"
  legacy_files="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["existing_files"])' "$legacy_json")"
  legacy_new="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["new_diff_hits"])' "$legacy_json")"
  if [[ "$legacy_new" -gt 0 ]]; then
    echo "[FAIL] Zero-backwards-compatibility violation: $legacy_new new legacy/compat line(s) added in current diff!"
    python3 -c 'import json,sys
for s in json.loads(sys.argv[1])["new_diff_samples"]:
    print("       " + s)' "$legacy_json"
    echo "       IMMEDIATE CLEANUP REQUIRED: Spiti+ never keeps backwards-compatibility shims; migrate callers and delete."
    failures=$((failures + 1))
  else
    echo "[OK] Zero new legacy/backwards-compat lines in current diff"
  fi
  if [[ "$legacy_existing" -gt 0 ]]; then
    echo "[WARN / IMMEDIATE CLEANUP] Found $legacy_existing existing legacy/compat reference(s) across $legacy_files source file(s)."
    echo "       Any touched or adjacent legacy shim MUST be deleted immediately (never leave behind as a follow-up):"
    python3 -c 'import json,sys
for rel, cnt in json.loads(sys.argv[1])["top_files"]:
    print(f"         {cnt:3d}  {rel}")' "$legacy_json"
  else
    echo "[OK] Zero legacy/backwards-compat references across source tree"
  fi

  if [[ "$failures" -gt 0 ]]; then
    echo "Doctor failed with $failures error(s)." >&2
    return 1
  fi
  echo "Doctor passed: environment is ready to drive Spiti+."
}

cmd_snapshot_db() {
  local src="${1:-}"
  if [[ -z "$src" ]]; then
    echo "Usage: verify-spiti.sh snapshot-db <source-sqlite> [dest-dir]" >&2
    return 2
  fi
  if [[ ! -f "$src" ]]; then
    echo "Source SQLite file not found: $src" >&2
    return 1
  fi
  local dest_dir="${2:-/tmp/verify-spiti-scratch-db-$(date -u +%Y%m%dT%H%M%SZ)}"
  case "$dest_dir" in
    "$LIVE_CONTAINER"*)
      echo "Refusing to write snapshot inside live container: $dest_dir" >&2
      return 1
      ;;
  esac
  mkdir -p "$dest_dir"
  local dest_file="$dest_dir/workspace.sqlite"
  sqlite3 -readonly "$src" ".timeout 5000" ".backup '$dest_file'"
  echo "$dest_file"
}

# Drive configurations populate the test plan local to cmd_drive.
list_drive_features() {
  printf '  %s\n' prose-typing pinned-sidebar
  declare -F | awk '$3 ~ /^configure_drive_/ {
    name = $3
    sub(/^configure_drive_/, "", name)
    print "  " name
  }'
}

configure_drive_prose-typing-components() {
  only_testing=(
    "-only-testing:SpitiTests/Spec010FeatureTests/testAgentPlaybackShowsCursorBeforeTextAndKeepsIdentityAfterLocalEdit"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testNativePlainTypingFastPathMatchesFullStyleByteForByteAcrossRichDocument"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testNativePlainTypingTimingProbeOn8400CharRichDocument"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testTypingLatencyOnLargeDocumentStaysFast"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testSyntaxCharImmediatelyAfterFastPathTransitionsCleanlyToFullStyling"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testUndoAndRedoAcrossFastPathEdits"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testPlainNewlineInsertDeleteAndFirstCharUseFastPathWithByteParity"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testPlainNewlineTimingProbeOn8400CharRichDocument"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testInterrogateRegressionsFastPathParityAcrossMarkdownConstructs"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testHugeNoteSingleRendererTypingTimingProbe"
    "-only-testing:SpitiTests/SegmentedEditorTests/testSessionCoalescesRapidProseEditsAndFlushesDeterministically"
    "-only-testing:SpitiTests/SegmentedEditorTests/testFlushPendingPersistPreservesFastDebouncedEditsBeforeLeavingEditMode"
  )
  if [[ "$platform" == "mac" ]]; then
    only_testing+=(
      "-only-testing:SpitiTests/MarkdownNativeEditorTests/testMacCatalystDisablesSystemAutocorrectAndInlinePredictions"
    )
  fi
}

configure_drive_code-block-typing() {
  only_testing=(
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testCodeBlockPlainTypingFastPathPreservesSyntaxHighlightingParityAndUndoRedo"
    "-only-testing:SpitiTests/MarkdownNativeEditorTests/testCodeBlockPlainTypingTimingProbeOn60LineBlockIn8500CharNote"
    "-only-testing:SpitiTests/CodeSyntaxHighlighterTests"
    "-only-testing:SpitiTests/CodeBlockEditEngineTests"
    "-only-testing:SpitiTests/SegmentedEditorTests/testNativeUIKitHierarchyForCodeBlockEditorAndReadCard"
    "-only-testing:SpitiTests/SegmentedEditorTests/testCollapsedCodeBlockEndCaretMapsInsideBodyAndCrossBoundaryEditsStayClean"
  )
}

configure_drive_tree-and-view-switching() {
  only_testing=(
    "-only-testing:SpitiTests/WorkspaceSidebarTreeTests"
    "-only-testing:SpitiTests/ViewsTests"
    "-only-testing:SpitiTests/KanbanTests"
    "-only-testing:SpitiTests/TodosTests"
    "-only-testing:SpitiTests/CalendarTests"
  )
}

configure_drive_templates() {
  only_testing=(
    "-only-testing:SpitiTests/TemplateTests"
    "-only-testing:SpitiTests/PinnedCommandsTests"
  )
}

configure_drive_inlined-views() {
  only_testing=(
    "-only-testing:SpitiTests/InlineViewBlockTests"
  )
}

configure_drive_pad-annotations() {
  only_testing=(
    "-only-testing:SpitiTests/PluginHostTests/testPadPluginCreatesDecoratesAndFocusesAnchoredCard"
    "-only-testing:SpitiTests/PluginHostTests/testPadAnchoredMarginRailAndPopoverMountInEditor"
  )
}

configure_drive_pad-review-ui() {
  if [[ "$platform" == "mac" ]]; then
    only_testing=(
      "-only-testing:SpitiTests/PluginHostTests/testPadAnchoredMarginRailAndPopoverMountInEditor"
    )
  else
    scheme="SpitiUIReview"
    only_testing=(
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadMixedReviewShowsInlineQuestionAndSavedDecision"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadEditsSuggestionInPlaceAndSavesItsWording"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadInlineOptionEditingKeepsOtherNoteAndRetryIndependent"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadOptionFocusHandoffRestoresReplyControls"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadOptionFocusLossOffersMarkedWordingRecovery"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadTallQuestionRevealsActiveOptionAboveKeyboard"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPadCompactDiscussionShowsItsPassage"
    )
  fi
}

configure_drive_split-panes() {
  only_testing=(
    "-only-testing:SpitiTests/WorkspaceSplitHierarchyTests"
    "-only-testing:SpitiTests/WorkspaceLayoutTests"
    "-only-testing:SpitiTests/NavigationHoverPreviewTests"
    "-only-testing:SpitiTests/SegmentedEditorTests/testSidebarRevisionTickSkipsPlainBodyEditsAndBumpsOnStructuralChanges"
  )
}

configure_drive_workspace-layouts() {
  only_testing=(
    "-only-testing:SpitiTests/WorkspaceLayoutTests"
    "-only-testing:SpitiTests/LayoutNativeUIHierarchyTests"
  )
}

configure_drive_command-palette() {
  only_testing=(
    "-only-testing:SpitiTests/LauncherDrillDownTests"
    "-only-testing:SpitiTests/LauncherTests"
    "-only-testing:SpitiTests/CommandPipelineTests"
    "-only-testing:SpitiTests/CommandPipelinePaneTests"
    "-only-testing:SpitiTests/CommandPipelineNativeUITests"
    "-only-testing:SpitiTests/KeymapStoreTests"
    "-only-testing:SpitiTests/WorkspaceNavigatorTests/testAbsoluteNoteURLUsesSystemHandlerEvenWithoutAValidSource"
    "-only-testing:SpitiTests/WorkspaceNavigatorTests/testOpenResolvedURLUsesThePluginPaneAndOriginalURLForExternalOpen"
    "-only-testing:SpitiTests/WorkspaceNavigatorTests/testDeclinedSystemURLReportsFailure"
    "-only-testing:SpitiTests/WorkspaceWebLinkTests/testNavigableWebURLNormalizesHostAndLocalhostAndRejectsUnsafeSchemes"
  )
}

configure_drive_composite-commands() {
  if [[ "$platform" == "ios" ]]; then
    scheme="SpitiUIReview"
    only_testing=(
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPipesAndSavesCommandInOmnibar"
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testOmnibarCompositionUsesUnifiedRow1HeaderWithInlinePipeButton"
    )
  else
    only_testing=(
      "-only-testing:SpitiTests/CommandPipelineTests"
      "-only-testing:SpitiTests/CommandPipelinePaneTests"
      "-only-testing:SpitiTests/CommandPipelineNativeUITests"
      "-only-testing:SpitiTests/SettingsTests"
      "-only-testing:SpitiTests/PinnedCommandsTests"
      "-only-testing:SpitiTests/MacHooksSettingsTests"
      "-only-testing:SpitiTests/MacHookFailureBannerTests"
      "-only-testing:SpitiTests/KeymapStoreTests/testKeymapRekeyPathOverridesUpdatesTargetsNestedSubfoldersAndHandlesCollisionsDeterministically"
      "-only-testing:SpitiTests/LocalDirectoryWorkspaceTests/testWorkspacePoolHandleRunOpenURIRouting"
      "-only-testing:SpitiTests/WorkspaceNavigatorTests/testOpenURIRoutesRegisteredSchemesOnlyWithExplicitHandler"
      "-only-testing:SpitiTests/WorkspaceNavigatorTests/testLauncherModifierDispositionOnlyOverridesAnExplicitChoice"
      "-only-testing:SpitiTests/WorkspaceNavigatorTests/testAbsoluteNoteURLUsesSystemHandlerEvenWithoutAValidSource"
      "-only-testing:SpitiTests/LauncherTests/testCanonicalParameterizedCommandIdentityCollapsesEmptyArgsAndSortsKeys"
      "-only-testing:SpitiTests/PluginHostTests/testPluginHostPrefixesLauncherCommandsWithPluginDisplayNameAndChecksPathExistence"
      "-only-testing:SpitiTests/PluginHostTests/testWithActiveSceneRoutesOpenPluginPaneToInvokingScene"
      "-only-testing:SpitiTests/PluginHostTests/testPluginHostExposesComputedDescriptorsAndClearsMetadataOnDisable"
    )
  fi
}

configure_drive_command-palette-release() {
  platform="mac"
  config="Release"
  configure_drive_command-palette
}

configure_drive_omnibar-e2e() {
  if [[ "$platform" == "mac" ]]; then
    scheme="SpitiMacUIReview"
    only_testing=(
      "-only-testing:SpitiMacUIReviewTests/OmnibarBDDWorkflowTests"
    )
  else
    scheme="SpitiUIReview"
    only_testing=(
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testOmnibarUnifiedPrimitivesEndToEnd"
    )
  fi
}

configure_drive_ios-keyboard-shift() {
  if [[ "$platform" == "ios" ]]; then
    scheme="SpitiUIReview"
    only_testing=(
      "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testIPhoneSoftwareKeyboardShiftDoesNotReengageInsideAutoPairedParens"
    )
  else
    only_testing=(
      "-only-testing:SpitiTests/DelimiterPairEditEngineTests"
      "-only-testing:SpitiTests/MarkdownNativeEditorTests"
      "-only-testing:SpitiTests/SegmentedEditorTests"
    )
  fi
}

configure_drive_archive-items() {
  only_testing=(
    "-only-testing:SpitiTests/ArchiveItemsTests"
    "-only-testing:SpitiTests/NoteMarkdownTests"
  )
}

configure_drive_hidden-paths() {
  only_testing=(
    "-only-testing:SpitiTests/HiddenPathsTests"
    "-only-testing:SpitiTests/LayeredSettingsTests"
  )
}

configure_drive_deep-links() {
  only_testing=(
    "-only-testing:SpitiTests/AppleCalendarMirrorTests"
  )
}

configure_drive_android-iphone-parity() {
  cross_platform=1
}

cmd_drive() {
  local feature="${1:-}"
  if [[ -z "$feature" ]]; then
    echo "Error: missing <feature>." >&2
    usage >&2
    return 2
  fi
  shift

  local platform="ios"
  case "$feature" in
    prose-typing|pinned-sidebar) platform="mac" ;;
  esac
  local config="Debug"
  local sim_id=""
  local evidence_dir=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --platform)
        platform="${2:?missing value for --platform}"
        shift 2
        ;;
      --config)
        config="${2:?missing value for --config}"
        shift 2
        ;;
      --simulator-id)
        sim_id="${2:?missing value for --simulator-id}"
        shift 2
        ;;
      --evidence-dir)
        evidence_dir="${2:?missing value for --evidence-dir}"
        shift 2
        ;;
      *)
        echo "Unknown option: $1" >&2
        usage >&2
        return 2
        ;;
    esac
  done

  case "$feature" in
    prose-typing|pinned-sidebar)
      if [[ "$platform" != "mac" || -n "$sim_id" ]]; then
        echo "$feature requires the Mac app and does not accept --simulator-id." >&2
        return 2
      fi
      if [[ "$config" != "Debug" ]]; then
        echo "$feature uses a synthetic workspace in an optimized Debug app." >&2
        return 2
      fi
      if [[ -z "$evidence_dir" ]]; then
        evidence_dir="$EVIDENCE_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-$feature"
      fi
      if [[ "$feature" == "prose-typing" ]]; then
        "$REPO_ROOT/tools/verify-harness/spiti-mac-harness" typing --host local --config Debug-O --out "$evidence_dir"
      else
        "$REPO_ROOT/tools/verify-harness/spiti-mac-harness" pinned-sidebar --out "$evidence_dir"
      fi
      return
      ;;
  esac

  local -a only_testing=()
  local scheme="Spiti"
  local cross_platform=0
  local configure="configure_drive_$feature"
  if ! declare -F "$configure" >/dev/null; then
    echo "Unknown feature: $feature" >&2
    printf 'Valid features:\n' >&2
    list_drive_features >&2
    return 2
  fi
  "$configure"

  local shared_m3_review=0
  if [[ "$platform" == "ios" ]] && is_m3_host; then
    shared_m3_review=1
  fi

  if [[ "$cross_platform" == 1 ]]; then
    if [[ "$shared_m3_review" == 1 ]]; then
      echo "Run Android and iPhone parity on M1. See ~/.agents/skills/m1-simulator-tests/SKILL.md." >&2
      return 2
    fi
    if [[ -z "$sim_id" || "$platform" != "ios" || "$config" != "Debug" ]]; then
      echo "Pass a disposable iPhone --simulator-id and use the default platform and configuration." >&2
      return 2
    fi
    if [[ -z "$evidence_dir" ]]; then
      evidence_dir="$EVIDENCE_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-$feature"
    fi
    SPITI_E2E_ARTIFACTS_DIR="$evidence_dir" \
      "$REPO_ROOT/scripts/verify-cross-platform-sync.sh" --ios-device "$sim_id"
    return
  fi

  if [[ ! -f "$NOTES_PEER_PKG" ]]; then
    echo "Missing NotesPeer at $NOTES_PEER_PKG. Run doctor first." >&2
    return 1
  fi

  local ts
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  if [[ -z "$evidence_dir" ]]; then
    evidence_dir="$EVIDENCE_ROOT/${ts}-${feature}"
  fi
  mkdir -p "$evidence_dir"

  local review_id
  review_id="$(uuidgen)"
  local destination=""
  local xcode_config="$config"
  local effective_build_config="$config"
  local -a extra_build_args=()
  if [[ "$config" == "Release" ]]; then
    # SpitiTests uses @testable import Spiti and #if DEBUG test hooks (e.g. setReviewRoster, SPITI_UI_REVIEW_ID),
    # while SPM dependencies like Yams rely on their own SWIFT_ACTIVE_COMPILATION_CONDITIONS (SWIFT_PACKAGE).
    # Build the Debug scheme with SWIFT_OPTIMIZATION_LEVEL=-O to run optimized Release-speed perf probes cleanly.
    xcode_config="Debug"
    effective_build_config="Debug-O"
    extra_build_args+=("SWIFT_OPTIMIZATION_LEVEL=-O")
  fi
  case "$platform" in
    ios)
      sim_id="$(resolve_simulator_id "$sim_id" "$shared_m3_review")" || return $?
      destination="platform=iOS Simulator,id=$sim_id"
      if [[ "$shared_m3_review" == 1 ]]; then
        extra_build_args+=("-parallel-testing-enabled" "NO")
      fi
      ;;
    mac)
      if [[ "$scheme" == "SpitiMacUIReview" ]]; then
        destination="platform=macOS"
        extra_build_args+=("-allowProvisioningUpdates")
      else
        destination="platform=macOS,variant=Mac Catalyst"
        extra_build_args+=("CODE_SIGNING_ALLOWED=NO")
      fi
      ;;
    *)
      echo "Invalid --platform: $platform (expected ios or mac)" >&2
      return 2
      ;;
  esac

  echo "=== verify-spiti drive: $feature ==="
  echo "Platform:    $platform ($destination)"
  echo "Config:      $config"
  echo "Review ID:   $review_id"
  echo "DerivedData: managed warm slot via tools/xcode-verify"
  echo "Evidence:    $evidence_dir"

  local guardrails_rc=0
  python3 "$GUARDRAILS_SCRIPT" "$REPO_ROOT" >"$evidence_dir/guardrails.log" 2>&1 || guardrails_rc=$?

  # Static check: ensure no NSFontManager calls crept into apps/ios/Spiti
  local nsfont_hits=0
  if grep -rn "NSFontManager" "$REPO_ROOT/apps/ios/Spiti" >"$evidence_dir/nsfontmanager-check.log" 2>&1; then
    nsfont_hits="$(wc -l < "$evidence_dir/nsfontmanager-check.log" | tr -d ' ')"
  else
    echo "No NSFontManager references found in apps/ios/Spiti." >"$evidence_dir/nsfontmanager-check.log"
  fi

  # Zero-backwards-compatibility check: fail if diff adds any legacy/compat code; log all existing hits for immediate cleanup
  local legacy_json legacy_existing_hits legacy_new_diff_hits
  legacy_json="$(check_legacy_compat "$evidence_dir/legacy-compat-check.log")"
  legacy_existing_hits="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["existing_hits"])' "$legacy_json")"
  legacy_new_diff_hits="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["new_diff_hits"])' "$legacy_json")"

  local xcode_rc=0
  local result_bundle="$evidence_dir/tests-$review_id.xcresult"
  local -a cmd=(
    "$XCODE_VERIFY" test
    -project "$PROJECT_PATH"
    -scheme "$scheme"
    -configuration "$xcode_config"
    -destination "$destination"
    -resultBundlePath "$result_bundle"
    "${only_testing[@]}"
  )
  if [[ ${#extra_build_args[@]} -gt 0 ]]; then
    cmd+=("${extra_build_args[@]}")
  fi

  set +e
  SPITI_UI_REVIEW_ID="$review_id" \
    TEST_RUNNER_SPITI_UI_REVIEW_ID="$review_id" \
    TEST_RUNNER_SPITI_PERF_BUILD_CONFIG="$effective_build_config" \
    TEST_RUNNER_SPITI_LAUNCHER_BENCH_SNAPSHOT_DB="${SPITI_LAUNCHER_BENCH_SNAPSHOT_DB:-}" \
    "${cmd[@]}" >"$evidence_dir/xcodebuild.log" 2>&1
  xcode_rc=$?
  set -e

  local git_rev
  git_rev="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

  python3 - "$evidence_dir" "$feature" "$platform" "$config" "$effective_build_config" "$destination" "$review_id" "$git_rev" "$guardrails_rc" "$xcode_rc" "$nsfont_hits" "$legacy_existing_hits" "$legacy_new_diff_hits" "$result_bundle" <<'PY'
import json, pathlib, re, sys

(
    evidence_dir,
    feature,
    platform,
    config,
    effective_build_config,
    destination,
    review_id,
    git_rev,
    guardrails_rc,
    xcode_rc,
    nsfont_hits,
    legacy_existing_hits,
    legacy_new_diff_hits,
    result_bundle,
) = sys.argv[1:]

log_path = pathlib.Path(evidence_dir) / "xcodebuild.log"
log_text = log_path.read_text(encoding="utf-8", errors="replace")

passed = re.findall(r"Test Case '([^']+)' passed \(([\d.]+) seconds\)", log_text)
failed = re.findall(r"Test Case '([^']+)' failed \(([\d.]+) seconds\)", log_text)
benchmarks = re.findall(r"(PERF_BENCHMARK_[^\r\n]+)", log_text)

summary = {
    "feature": feature,
    "git_rev": git_rev,
    "platform": platform,
    "configuration": config,
    "effective_build_config": effective_build_config,
    "destination": destination,
    "spiti_ui_review_id": review_id,
    "guardrails_exit_code": int(guardrails_rc),
    "xcodebuild_exit_code": int(xcode_rc),
    "result_bundle": result_bundle,
    "nsfontmanager_hits": int(nsfont_hits),
    "legacy_compat_existing_hits": int(legacy_existing_hits),
    "legacy_compat_new_diff_hits": int(legacy_new_diff_hits),
    "tests_passed": len(passed),
    "tests_failed": len(failed),
    "passed_cases": [{"name": n, "seconds": float(s)} for n, s in passed],
    "failed_cases": [{"name": n, "seconds": float(s)} for n, s in failed],
    "perf_benchmarks": benchmarks,
    "evidence_dir": evidence_dir,
}

summary_path = pathlib.Path(evidence_dir) / "summary.json"
summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

print(json.dumps({
    "feature": summary["feature"],
    "git_rev": summary["git_rev"],
    "platform": summary["platform"],
    "configuration": summary["configuration"],
    "guardrails_exit_code": summary["guardrails_exit_code"],
    "xcodebuild_exit_code": summary["xcodebuild_exit_code"],
    "legacy_compat_existing_hits": summary["legacy_compat_existing_hits"],
    "legacy_compat_new_diff_hits": summary["legacy_compat_new_diff_hits"],
    "tests_passed": summary["tests_passed"],
    "tests_failed": summary["tests_failed"],
    "perf_benchmarks": summary["perf_benchmarks"],
    "summary_json": str(summary_path),
}, indent=2))

if (summary["guardrails_exit_code"] or summary["xcodebuild_exit_code"]
        or summary["legacy_compat_new_diff_hits"] or not passed or failed):
    print(f"Drive failed. Inspect the checks and test cases in {summary_path}", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$feature" == "omnibar-e2e" && "$platform" == "mac" ]]; then
    python3 "$SCRIPT_DIR/export-omnibar-captures.py" "$result_bundle" "$evidence_dir"
  fi

  echo "Drive succeeded. Evidence preserved at: $evidence_dir"
}

cmd_cleanup() {
  echo "=== verify-spiti cleanup ==="
  if [[ -d "$OLD_SCRATCH_DERIVED_DATA" ]]; then
    rm -rf "$OLD_SCRATCH_DERIVED_DATA"
    echo "[OK] Removed derived data: $OLD_SCRATCH_DERIVED_DATA"
  else
    echo "[OK] Derived data already clean: $OLD_SCRATCH_DERIVED_DATA"
  fi

  local removed=0
  for path in $SCRATCH_GLOB; do
    if [[ -e "$path" ]]; then
      rm -rf "$path"
      echo "[OK] Removed scratch path: $path"
      removed=$((removed + 1))
    fi
  done
  if [[ "$removed" -eq 0 ]]; then
    echo "[OK] No temporary scratch dirs to remove"
  fi

  if [[ -d "$EVIDENCE_ROOT" ]]; then
    echo "[OK] Evidence preserved at: $EVIDENCE_ROOT"
  else
    echo "[OK] Evidence root (not yet created): $EVIDENCE_ROOT"
  fi
}

main() {
  local subcmd="${1:-}"
  if [[ -z "$subcmd" ]]; then
    usage >&2
    return 2
  fi
  shift
  case "$subcmd" in
    doctor)
      cmd_doctor "$@"
      ;;
    drive)
      cmd_drive "$@"
      ;;
    real-app-typing)
      python3 "$SCRIPT_DIR/real-app-typing.py" "$@"
      ;;
    snapshot-db)
      cmd_snapshot_db "$@"
      ;;
    cleanup)
      cmd_cleanup "$@"
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      echo "Unknown subcommand: $subcmd" >&2
      usage >&2
      return 2
      ;;
  esac
}

main "$@"
