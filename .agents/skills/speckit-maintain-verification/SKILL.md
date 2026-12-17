---
name: speckit-maintain-verification
description: Mandatory after_implement and after_converge hook that checks whether the diff affects any verify-spiti surface or adds a new user-facing feature, and automatically runs targeted verify-spiti maintenance and feature-map sync before ship-verify.
compatibility: Requires spec-kit project structure with .specify/ directory and .agents/skills/verify-spiti/
metadata:
  author: spiti
  source: maintain-verification:commands/speckit.maintain-verification.md
  version: 1.0.0
---

# Maintain Verification (`after_implement` / `after_converge` Hook)

You are running the mandatory `after_implement` / `after_converge` verification-maintenance hook (runs at `priority: 15`, right after `native-ui-audit.review` and before `ship-verify`).

## Non-Negotiable Rules

1. Never pause to ask "should I update `verify-spiti`?". Decide deterministically from the diff: skip in one line if unaffected, or run maintenance and commit the updates automatically before `ship-verify` lands the branch.
2. **Zero Backwards Compatibility (Immediate Legacy Cleanup):** Spiti+ **NEVER** keeps backwards-compatibility shims, legacy decoders, old-format fallbacks, or deprecated wrappers. Before handing off to `ship-verify`, **always** run the legacy check (even if no `verify-spiti` UI surface changed):
   - If the branch diff introduces **any** `legacy` / `backward(s)-compat` / `compat-shim` line, or if any touched file still carries a `legacy` compatibility shim (e.g. `LegacyKeys`, `LegacyNode`, pre-canonical decoders, old persisted-state fallbacks), **do not pass to `ship-verify` and do not leave it as a follow-up** — migrate callers and delete it immediately, then re-verify.

## Step 0: Mandatory Immediate Legacy Cleanup Gate (Always Runs)

Run on EVERY branch before Step 1:
- Inspect `git diff origin/master...HEAD` (and working tree) plus any touched source files under `apps/ios/Spiti`, `apps/android`, `crates`, and `apps/backend` for `legacy`, `backward(s)-compat`, or `compat-shim` (case-insensitive).
- `verify-spiti.sh doctor` enforces this automatically and exits non-zero if any new `legacy`/compat line was added.
- If ANY match exists in the diff or in touched files: **trigger immediate cleanup** — migrate callers/data to the canonical representation, delete the legacy shim completely, run tests, and re-run `verify-spiti.sh doctor` until clean.

## Step 1: Deterministic Relevance Gate

Inspect the changed files in this branch (`git diff --name-only origin/master...HEAD`, or `git diff --name-only HEAD~1..HEAD` if already on `master`):

- **Trigger maintenance** if ANY changed file matches:
  1. `apps/ios/Spiti/*.swift` (any UI screen, editor, parser, sidebar, saved view, split pane, or store hot path)
  2. `apps/ios/project.yml` or `apps/ios/scripts/check-ios-guardrails.py`
  3. `crates/notes-peer/src/markdown.rs`, `folder.rs`, or `ffi.rs`
  4. Any new top-level user-facing feature/view not yet listed in `.agents/skills/verify-spiti/features/README.md`
- **Skip immediately** (no-op) if none of the above changed (for example: docs-only, specs-only, CLI-only, or Android-only changes). Record `maintain-verification: skipped (no verify-spiti surface touched)` and hand off to `ship-verify`.

## Step 2: Run Targeted Verification & Sync the Map

When triggered:

1. Read `.agents/skills/verify-spiti/SKILL.md` and `.agents/skills/verify-spiti/features/README.md`.
2. Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` (ensuring `build/notes-peer` exists or is symlinked if in a worktree).
3. Map the diff to the affected feature(s) in `.agents/skills/verify-spiti/features/`:
   - `prose-typing`: `SegmentedProseTextView.swift`, `MarkdownProseParser.swift`, `MarkdownEditingProjection.swift`, `SegmentedEditorSession.swift`, `WorkspaceStore.swift`, `crates/notes-peer/src/markdown.rs`
   - `code-block-typing`: `CodeSyntaxHighlighter.swift`, `CodeBlockEditEngine.swift`, `SegmentedProseTextView.swift`
   - `tree-and-view-switching`: `TodosView.swift`, `SavedViewDetailView.swift`, `WorkspaceViews.swift`, `WorkspaceSidebarOutlineView.swift`, `WorkspaceSidebarTree.swift`, `NoteSummary.swift`
   - `split-panes`: `WorkspaceSplitView.swift`, `WorkspaceSplitTreeView.swift`, `WorkspaceLayoutController.swift`, `WorkspaceLayoutModels.swift`, `WorkspaceStore.swift`
   - **New user-facing surface** (e.g., a new view mode, tab, or screen not yet mapped): add a new `<feature>.md` under `.agents/skills/verify-spiti/features/` (using the four required H2s: `Sub-features`, `How to get to it (user POV)`, `Driving it with verify-spiti`, `Gotchas`), register it in `features/README.md`, and add its `drive <feature>` case to `scripts/verify-spiti.sh` if it has a runnable test/probe suite.
4. Drive each affected feature with `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive <feature> --platform mac --config Release` (or `--platform ios` when iOS-only paths changed), inspect `summary.json`, and run `verify-spiti.sh cleanup`.
5. **Fix vs. sync:**
   - If driving a feature reveals a real regression or performance blowup (e.g., plain typing >5 ms, code-block typing >16.7 ms, guardrail failure, broken test), fix the code regression first and re-drive until green.
   - If selectors, test names, gotchas, or behavior legitimately changed, update the corresponding `.agents/skills/verify-spiti/features/*.md` and `scripts/verify-spiti.sh` so the skill stays true to the app.
6. If any files under `.agents/skills/verify-spiti/` changed, commit them cleanly on the current branch (`chore(verify-spiti): sync feature map and harness for <feature>`) before handing off to `ship-verify`.
