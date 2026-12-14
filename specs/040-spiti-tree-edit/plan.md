# Implementation Plan: Hashless Path-Addressed `spiti` Tree Read & Edit API

**Branch**: `040-spiti-tree-edit` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/040-spiti-tree-edit/spec.md`

## Summary

Replace the hash-heavy `spiti edit --json` (v1 `base.sha256` + `base.text` + `after.text`), `spiti edit --manifest`, and `spiti properties --base-sha256` contracts with a single **hashless, path-addressed, storage-transparent tree API** (`spiti read <path> --json` and `spiti edit --json` / fixed-arity CLI shorthand). Agents address notes, sections, and items by clean slash paths without `.md` (`groceries/buy-olive-oil/steps/identify-distributors`), use 6 reserved structural keys (`title`, `checked`, `content`, `add`, `replace`, `delete`) plus flat single-line YAML frontmatter keys, and never have to distinguish inline checklist items from Option A companion `.md` files. In the same wave, collapse `live_edit.rs` and `guarded_edit.rs` into one atomic, projection-safe edit engine with SQLite-persisted session baselines and `path_locks`-guarded reads, update iOS/Mac link resolution so title-less relative links (`- [ ] [relPath.md]`) render the child's `# Title` without duplicate auto-appends, and align `apps/household-agent/src/pi-manager.ts`.

## Technical Context

**Language/Version**: Rust 2024 (`rust-toolchain.toml`), Swift 6 / iOS 26.0+ (`apps/ios/project.yml`), TypeScript / Node.js 22 (`apps/household-agent`)

**Primary Dependencies**: `notes-peer` (Loro CRDT + SQLite `CheckpointStore` + `FileProjection`), `tokio`, `serde`/`serde_json`, `rusqlite`, SwiftUI (`apps/ios/Spiti`), Node `test` runner (`apps/household-agent`)

**Storage**: `workspace.sqlite` (per-group `CheckpointStore` + new `session_read_baseline` table) and synced Markdown workspace directory (`markdown/`)

**Testing**: `cargo test --locked --workspace`, `python3 apps/ios/scripts/check-ios-guardrails.py`, Xcode/Swift `SpitiTests` (unit + runtime hierarchy where UI is touched), `cd apps/household-agent && npm test`

**Target Platform**: Linux (`kind2` server) & macOS (`spiti` CLI/daemon), iOS 26.0+ & Mac Catalyst (`Spiti` app)

**Project Type**: Multi-app workspace (Rust CLI/daemon + shared CRDT crate + native SwiftUI iOS/Mac app + Node.js agent bridge)

**Performance Goals**: Single-note `spiti read` / `spiti edit` < 50ms local RPC (excluding intentional live-typing pacing); sublinear catalog lookups (preserving `crates/notes-peer/tests/scaling_invariants.rs`)

**Constraints**: Zero SHA-256 hashes exposed to agents; single-line scalar YAML frontmatter compatible with `NoteDocument.swift`; `require_projection: true` on all writes; atomic multi-file tree commits; no `#available(iOS ...)` fallbacks or custom material chrome on iOS

**Scale/Scope**: Household workspaces (hundreds to low thousands of Markdown notes, nested Option A trees up to ~4 levels deep, 4 MiB stdin payload limit)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — Preserves `lock: true` frontmatter enforcement, `.household.json` & path-traversal rejection, and `--group` scoping at the daemon boundary before any write executes.
- **II. Privacy by Default**: PASS — All operations stay local over the Unix control socket and SQLite; no private note contents are logged; no credentials touch the schema.
- **III. Clear App Ownership**: PASS — `apps/backend` owns the `spiti` CLI/daemon outline engine; `apps/ios` owns native rendering of title-less relative links using existing native `SwiftUI.List` and `SegmentedNoteEditor` surfaces; `apps/household-agent` owns Pi RPC/SSE/Telegram bridging. Markdown remains clean and directly human-editable.
- **IV. Reliable and Reversible Changes**: PASS — Collapsing `live_edit` + `guarded_edit` fixes two existing reliability bugs (`require_projection: false` write loss and non-atomic multi-file tree writes), adds SQLite-persisted `session_read_baseline` for whole-note overwrites/deletes, records `Changes` attribution with one-tap restore, and requires explicit `{ "delete": true }`.
- **V. Verification on Real Workflows**: PASS — Disposable temp workspaces and synthetic notes cover all Rust, Swift, and Node integration scenarios in [quickstart.md](quickstart.md) before shipping.

*Post-Phase-1 Re-check*: PASS — No constitutional violations; no complexity exceptions required.

## Project Structure

### Documentation (this feature)

```text
specs/040-spiti-tree-edit/
├── spec.md                       # Feature specification
├── plan.md                       # This file
├── research.md                   # Phase 0 architectural decisions & interrogation synthesis
├── data-model.md                 # TreePath, NodePatch, DocumentOutline, SessionBaseline
├── quickstart.md                 # End-to-end verification scenarios
└── contracts/
    └── spiti-cli-schema.md       # Hashless CLI + JSON + control socket contract
```

### Source Code (repository root)

```text
apps/backend/
├── src/
│   ├── bin/
│   │   ├── spiti.rs              # Strict pre-subcommand global flag parsing, `read`/`edit` CLI & shorthand flags
│   │   └── spiti_commands/       # Remove legacy `--manifest` / hash-based properties wrapper
│   ├── control_socket.rs         # `ControlRequest::Read` (with `path_locks`, `depth`, `session_id`) & `ControlRequest::TreeEdit`
│   ├── outline.rs                # NEW: Markdown <-> DocumentOutline parser/serializer, slugger, branch-preserving AST ops
│   ├── tree_edit.rs              # NEW: Unified atomic edit engine (replaces live_edit.rs + guarded_edit.rs)
│   ├── session_baseline.rs       # NEW: SQLite-persisted `session_read_baseline` store
│   ├── frontmatter.rs            # Clean unquoted single-line scalar YAML writer + typed JSON scalar decoder
│   └── workspace_peer.rs         # Atomic multi-note commit helper (`require_projection: true`) + diacritic-folded Option A slugs
└── tests/
    ├── tree_edit.rs              # NEW: 3-level groceries, promotion, auto-sort merge, paced-read lock, atomic rollback, baseline persistence
    └── search_cli.py             # Migrated off legacy `--manifest`

crates/notes-peer/
└── src/
    └── workspace_path.rs         # Unified leading-`/` normalization & clean diacritic-folded Option A child path helper

apps/ios/
├── Spiti/
│   ├── MarkdownBlocks.swift      # Recognize title-less `[relPath.md]` links uniformly in `extractLinkedWorkspacePaths` and parser
│   ├── WorkspacePath.swift       # Consistent relative link resolution for Option A companion links
│   ├── TodosModel.swift          # Render linked child's `# Title` as single source of truth for unaliased links (displayed in existing native `SwiftUI.List` todo rows)
│   └── SegmentedDocumentCodec.swift # Preserve linkTarget on title-less links (displayed in existing `SegmentedNoteEditor`)
└── SpitiTests/
    ├── TodosTests.swift          # Title-less link renders child `# Title`, zero duplicate auto-appends
    └── SegmentedEditorTests.swift # Title-less link round-trip & `NoteDocument` single-line YAML `isLocked`

apps/household-agent/
├── src/
│   └── pi-manager.ts             # Extract paths from unified `created`/`applied`/`deleted` results, fix hyphenated/`--json` activity regex, update system prompt
└── test/
    └── pi-manager.test.ts        # Cover unified edit responses, hyphenated paths, `--json` activity, and Telegram links
```

**Structure Decision**: Extends the existing 3-app workspace (`apps/backend`, `apps/ios`, `apps/household-agent`) plus `crates/notes-peer`.

### iOS Native UI Surface Statement

No new iOS/macOS UI screens, custom controls, toolbars, sheets, or chrome are introduced by this feature. All `apps/ios/` edits are pure model/parser updates (`MarkdownBlocks.swift`, `WorkspacePath.swift`, `TodosModel.swift`, `SegmentedDocumentCodec.swift`) feeding existing native platform views:
- `TodosView` (`SwiftUI.List` with native `List` rows) — receives the child note's `# Title` instead of the filename stem on unaliased relative links.
- `SegmentedNoteEditor` (existing native `UITextView` / `SwiftUI` editor container) — preserves link targets on title-less `[relPath.md]` links.
- `WorkspaceDocumentScreen` (`reconcileUnlinkedDescendants`) — skips already-linked title-less relative paths so no duplicate rows are appended.

Because no new UI surfaces or custom views are added, unit tests in `SpitiTests/TodosTests.swift` and `SpitiTests/SegmentedEditorTests.swift` cover the parser/model changes; existing UI hierarchy tests remain unchanged and passing.

## Complexity Tracking

No Constitution Check violations. Collapsing `live_edit.rs` and `guarded_edit.rs` into one unified `tree_edit.rs` + `outline.rs` engine reduces duplicate backend code paths while fixing proven data-safety bugs.
