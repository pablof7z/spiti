# Tasks: Unified Logical Paths & Scoped `--force` Options

**Input**: Design documents from `specs/050-unified-logical-paths/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/logical-paths-and-force.md`

## Phase 1: Core Single-Place Resolver (`crates/notes-peer`)

- [ ] T001 Create `crates/notes-peer/src/logical_path.rs` implementing `LogicalPath`, `PathResolver`, `ResolvedWrite`, `suggest_hint_for_missing`, `companion_dir_for_storage`, `matches_prefix`, and `resolve_markdown_link` (both `.md` and logical links). Export from `crates/notes-peer/src/lib.rs`.
- [ ] T002 Expose pure UniFFI functions in `crates/notes-peer/src/ffi.rs`: `logical_path_for_storage`, `logical_path_map` (batch O(N) `Vec<LogicalPathMapping>`), `resolve_logical_note_path`, `resolve_markdown_link`.
- [ ] T003 Add comprehensive Rust tests in `crates/notes-peer/tests/logical_path.rs` covering root `README.md`, `path1.md`, solo `path1/README.md`, coexisting `path1.md` + `path1/README.md` (`/path1` + `/path1/README`), case-insensitive `readme.md`, create precedence (always `path1.md` even when `path1/` has children), literal `.md` names (`workout.md` -> `workout.md.md`), missing-path `.md` / `README.md` hints, and Markdown link resolution.

## Phase 2: Scoped `--force` & Unified CLI / Daemon (`apps/backend`)

- [ ] T004 Create `apps/backend/src/force.rs` with `ForceOption` (`accept-md-extension`, `skip-read-check`, `ignore-hook-filter`), `ForceFlags`, CLI arg parser (rejecting bare `--force` and unknown options), and `--force-help` renderer.
- [ ] T005 Slim `apps/backend/src/cli_path.rs` to a thin wrapper over `notes_peer::logical_path::PathResolver` (removing duplicate `CliPathIntent` / `ambiguous` / `create_folder_readme_if_dir_exists` logic).
- [ ] T006 Update `apps/backend/src/control_socket.rs`, `apps/backend/src/tree_edit.rs`, `apps/backend/src/live_edit.rs`, `apps/backend/src/guarded_edit.rs`, `apps/backend/src/outline.rs`, `apps/backend/src/workspace_peer.rs`, `apps/backend/src/hooks.rs`, and `apps/backend/src/bin/spiti_commands/search.rs` to use `PathResolver` (emitting `/`-prefixed logical paths everywhere), enforce `accept-md-extension` on creation of `.md`-ending logical paths, enforce `skip-read-check` / `ignore-hook-filter` via `ForceFlags`, and support `NodePatch.force` in JSON.
- [ ] T007 Update `apps/backend/src/bin/spiti.rs` to remove bare `--force`, parse `--force <opt>` / `--force=<opt>` / comma-separated / repeatable, handle `--force-help` globally and per-subcommand, and update `USAGE` text.
- [ ] T008 Update and expand backend tests (`apps/backend/tests/cli_batches.rs`, `live_edit.rs`, `spiti_groups.rs`, `tree_edit.rs`, `search_cli.py`) to verify canonical `/`-prefixed paths, coexisting `path1.md` + `path1/README.md`, `.md` creation guard + `accept-md-extension` (CLI and JSON), bare `--force` rejection, `--force-help`, and missing `.md` hints.

## Phase 3: iOS / Mac Catalyst UniFFI & Swift Callers (`apps/ios`)

- [ ] T009 Regenerate `NotesPeer` UniFFI Swift bindings & XCFramework via `apps/ios/scripts/build-notes-peer.sh`.
- [ ] T010 Update `apps/ios/Spiti/WorkspacePath.swift`, `WorkspaceSidebarTree.swift`, `QuickOpenModel.swift`, `LayeredSettings.swift`, and `WorkspaceScope.swift` to delegate logical-path & companion-directory disambiguation to `NotesPeer` (`logicalPathMap`, `logicalPathForStorage`, `resolveLogicalNotePath`, `resolveMarkdownLink`) so coexisting `path1.md` + `path1/README.md` appear as `/path1` and `/path1/README` cleanly while on-disk relative `.md` links remain portable.
- [ ] T011 Add Swift unit tests in `apps/ios/SpitiTests/` covering coexisting `path1.md` + `path1/README.md` in sidebar tree, Quick Open, and link resolution, plus `python3 apps/ios/scripts/check-ios-guardrails.py`.

## Phase 4: Verification, Interrogation & Deploy

- [ ] T012 Run `tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`, `python3 apps/backend/tests/search_cli.py`, `python3 apps/ios/scripts/check-ios-guardrails.py`, and iOS/Mac tests.
- [ ] T013 Interrogate the full implementation with adversarial subagents, fix any proven findings, and re-verify.
- [ ] T014 Merge `050-unified-logical-paths` to `master`, push, remove worktree via `tools/worktree-rm`, and deploy to Mac, iPhone, and Kind2 (per `$deploy`).
