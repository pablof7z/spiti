# Quickstart Validation Guide: Hashless Path-Addressed `spiti` Tree API

**Feature**: `040-spiti-tree-edit` | **Date**: 2026-12-14

All validation runs against disposable local temp workspaces and synthetic notes (never live household data).

## Prerequisites

- Rust toolchain (`cargo test --locked --workspace`)
- Xcode / Swift toolchain (`swift test`, `python3 apps/ios/scripts/check-ios-guardrails.py`)
- Node.js (`npm test` in `apps/household-agent`)

## Scenario 1: 3-Level Groceries Tree Create, Promote, Check & Delete (Rust Integration)

1. Start a disposable `spiti daemon` in a temp `--state-dir` with a synthetic group (`Probe`).
2. Pipe Example A from [spiti-cli-schema.md](contracts/spiti-cli-schema.md) into `spiti --socket <sock> --group <id> edit --json`.
   - **Expected**: `ok: true`, `groceries.md`, `groceries/buy-cheese.md`, and `groceries/buy-olive-oil.md` created atomically; `groceries.md` contains `- [ ] Buy milk` (inline) and `- [ ] [groceries/buy-cheese.md]` / `- [ ] [groceries/buy-olive-oil.md]` (title-less relative links); zero `sha256` keys in output.
3. Run `spiti --socket <sock> --group <id> read groceries --json` (with `SPITI_SESSION_ID=sess-1`).
   - **Expected**: typed JSON properties, shallow children, zero `sha256` keys.
4. Pipe Example B (promoting `groceries/buy-olive-oil/steps/identify-distributors`) and Example C (checking `buy-milk`, deleting `buy-cheese`, adding `"Buy diapers"`).
   - **Expected**: `groceries/buy-olive-oil/identify-distributors.md` created with single-line YAML frontmatter + `# Identify distributors`, parent line rewritten to `- [x] [buy-olive-oil/identify-distributors.md]`, `buy-milk` checked, `buy-cheese` removed, `"Buy diapers"` appended.

## Scenario 2: Concurrency, Locking & Data-Safety Invariants (Rust Integration)

Run `cargo test --locked --workspace`:
- **iOS auto-sort merge**: Simulate `toggleAndSortChecklist` moving `- [x] Buy milk` to the bottom while an agent concurrently checks `buy-cheese` and adds `"Buy diapers"` → both changes preserved cleanly.
- **Paced read lock**: Run `ControlRequest::Read` concurrently with paced typing → read waits on `path_locks` and never sees a partial burst.
- **Atomic locked tree**: Attempt a multi-note tree write where one child or parent has `lock: true` → returns `locked` and leaves zero orphan files on disk or in `notes-peer`.
- **Unreconciled disk edit**: Modify a managed `.md` file on disk before `reconcile_files()` and run `spiti edit` → returns `conflict` (`ProjectionChanged`) instead of losing the write.
- **Session baseline across daemon restart**: Read with `SPITI_SESSION_ID`, restart daemon, verify whole-note overwrite detects concurrent human edit via SQLite `session_read_baseline`.
- **CLI global flag isolation**: `spiti --socket <sock> edit groceries/things-to-buy --add "--group"` succeeds and adds literal `--group`.

## Scenario 3: iOS/Mac Title-Less Link Rendering, Dedup & YAML Compatibility (Swift)

Run `python3 apps/ios/scripts/check-ios-guardrails.py` and iOS unit tests (`SpitiTests`):
- Parent note with `- [ ] [groceries/buy-olive-oil.md]` renders child's `# Buy olive oil` (not filename stem) in `TodosModel` and `SegmentedNoteEditor`.
- `WorkspaceDocumentScreen.reconcileUnlinkedDescendants` appends zero duplicate links.
- `NoteDocument` parses `spiti`-generated single-line YAML frontmatter as structured (never `.opaque`), preserving `canEditProperties == true` and `isLocked == true` when `lock: true`.

## Scenario 4: Household Agent (`pi-manager.ts`) Integration (Node)

Run `cd apps/household-agent && npm test`:
- `extractEditedPathsFromToolResult` emits `note_link` SSE events and Telegram `Updated ...` links for `created`, `applied`, and `deleted` statuses in unified `spiti edit` output.
- `classifyToolActivity` parses hyphenated paths (`groceries/buy-olive-oil`), quoted paths, and `spiti edit --json`.
