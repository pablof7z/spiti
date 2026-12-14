# Tasks: Hashless Path-Addressed `spiti` Tree Read & Edit API

**Input**: Design documents from `/specs/040-spiti-tree-edit/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/spiti-cli-schema.md`, `quickstart.md`

## Phase 1: Setup & Foundation

- [X] T001 Add ordered path-map deserialization (`OrderedPatches`) without extra dependencies and verify `apps/backend/Cargo.toml` dependencies
- [X] T002 Add clean diacritic-folded Option A slugging helper (`slugify_label` and `propose_child_path`) in `crates/notes-peer/src/workspace_path.rs` and `apps/backend/src/outline.rs`
- [X] T003 Fix `apps/backend/src/frontmatter.rs` to emit clean unquoted single-line scalar YAML keys/values compatible with iOS `NoteDocument` (rejecting multi-line lists/objects) and decode scalar YAML into typed JSON values

## Phase 2: Core Backend Engine (`outline.rs`, `session_baseline.rs`, `tree_edit.rs`)

- [X] T004 Implement SQLite-persisted `session_read_baseline` table and API in `crates/notes-peer/src/checkpoint.rs` (keyed by `(session_id, path)` inside `workspace.sqlite`)
- [X] T005 Implement `apps/backend/src/outline.rs` (`DocumentOutline`, `ReadBlock`, `ReadItem`, `TreePath`, slugging, branch-preserving indented checklist/continuation handling, and Markdown serializer emitting title-less relative file links `- [ ] [relPath.md]`)
- [X] T006 Implement unified atomic edit engine in `apps/backend/src/tree_edit.rs` supporting path-keyed `NodePatch` maps (6 reserved keys `title`, `checked`, `content`, `add`, `replace`, `delete` + flat frontmatter), transparent inline-to-Option-A promotion, atomic multi-file commit with `require_projection: true`, live presence/typing, `lock: true` / `.household.json` rejection, `--dry-run`, and `SessionBaseline` enforcement on whole-note overwrite/delete
- [X] T007 Wire `ControlRequest::Read` (with `path_locks`, `depth`, `session_id` baseline recording, zero hashes) and `ControlRequest::TreeEdit` in `apps/backend/src/control_socket.rs`

## Phase 3: CLI Surface & Rust Tests

- [X] T008 Update `apps/backend/src/bin/spiti.rs` to parse global flags strictly before subcommands, implement hashless `spiti read <path> [--json] [--depth N]`, `spiti edit --json [--dry-run] [--force]`, and fixed-arity `spiti edit <tree-path> --check|--uncheck|--delete|--add|--prop|--unset-prop|--title|--replace`
- [X] T009 Add comprehensive Rust integration tests in `apps/backend/tests/tree_edit.rs` covering 3-level groceries creation, grandchild promotion, check/delete/add/replace, iOS auto-sort concurrent merge, paced-edit read locking, unreconciled disk edit conflict, atomic locked-tree rollback, SQLite session baseline across daemon restart, ambiguous duplicate rejection, and global-flag isolation
- [X] T010 Update `apps/backend/tests/live_edit.rs` and `apps/backend/tests/cli_batches.rs` and verify `cargo test --locked --workspace` passes

## Phase 4: iOS/Mac Title-Less Relative Link Rendering & Dedup

- [X] T011 Update `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/TodosView.swift`, and `apps/ios/Spiti/SegmentedDocumentCodec.swift` so title-less relative links (`- [ ] [relPath.md]`) parse/round-trip cleanly, display the linked child's `# Title` as single source of truth, and never trigger duplicate auto-appends
- [X] T012 Add Swift unit tests in `apps/ios/SpitiTests/TodosTests.swift` and `apps/ios/SpitiTests/SegmentedEditorTests.swift` verifying title-less relative link rendering and round-trip; run `python3 apps/ios/scripts/check-ios-guardrails.py` and `xcodebuild test`

## Phase 5: Household Agent (`pi-manager.ts`) Integration

- [X] T013 Update `apps/household-agent/src/pi-manager.ts` to extract edited/created/deleted paths from unified `spiti edit` responses, fix `classifyToolActivity` for hyphenated/slash paths and `spiti edit --json`, and update `buildSystemPrompt` to teach the hashless path-addressed `spiti read` / `spiti edit` workflow
- [X] T014 Update `apps/household-agent/test/pi-manager.test.ts` to verify `note_link` SSE events and normalized paths; run `cd apps/household-agent && npm test`

## Phase 6: Final Verification & Mandatory Post-Implement Hooks

- [X] T015 Run full workspace test suite (`cargo test --locked --workspace`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `xcodebuild test`, `cd apps/household-agent && npm test`) and execute mandatory `after_implement` hooks (`speckit.native-ui-audit.review` and `speckit.ship-verify`)
