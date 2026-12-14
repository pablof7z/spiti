# Feature Specification: Hashless Path-Addressed `spiti` Tree Read & Edit API

**Feature Branch**: `040-spiti-tree-edit`  
**Created**: 2026-12-14  
**Status**: Draft  
**Input**: User design session & adversarial interrogation (`040-spiti-tree-edit`): replace hash-based `spiti read --json` / `spiti edit` / `spiti properties` contracts with a hashless, path-addressed, storage-transparent Workflowy-style tree API.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Create & Evolve Workflowy Hierarchies Without Managing Files or Hashes (Priority: P1)

As a household agent (Pi, Telegram, or CLI script), I want to create and update notes, sections, checklist items, and nested child notes using clean slash paths (no `.md`, no SHA-256 hashes, no `base.text`/`after.text` full-file rewrites), without having to know or care whether an item is currently stored as an inline Markdown line or as its own Option A companion file.

**Why this priority**: Eliminates massive token waste from 64-char SHA-256 hashes and full-file rewrites, and makes Spiti+'s Option A linked-note hierarchy the natural default instead of flat prose dumps or broken manual link wiring.

**Independent Test**: Run `spiti edit --json` to create `groceries` with three items under `Things to buy` (one plain `"Buy milk"`, one with `"assigned-to": "eleni"`, and one `"Buy olive oil"` with prose + a 4-item `"Steps"` checklist). Then patch `"groceries/buy-olive-oil/steps/identify-distributors"` with `checked: true`, `short-description`, and `content`, and patch `"groceries/things-to-buy/buy-milk"` (`checked: true`) and `"groceries/things-to-buy/buy-cheese"` (`delete: true`). Verify zero hashes in all inputs/outputs, clean Option A files on disk, title-less relative file links (`- [ ] [relPath]`), single-line YAML frontmatter, and atomic rollback if any target in the batch is `lock: true`.

**Acceptance Scenarios**:

1. **Given** an empty workspace, **When** an agent pipes a path-keyed JSON object for `"groceries"` containing inline items, property-bearing items, and nested `content` lists into `spiti edit --json`, **Then** `spiti` atomically writes `groceries.md` and all Option A child files (`groceries/buy-cheese.md`, `groceries/buy-olive-oil.md`), keeping leaf-only items inline (`- [ ] Buy milk`) and linking rich items via title-less relative links (`- [ ] [groceries/buy-cheese.md]`).
2. **Given** an inline item `- [ ] Identify distributors` under `## Steps` inside `groceries/buy-olive-oil.md`, **When** an agent patches `"groceries/buy-olive-oil/steps/identify-distributors"` with `short-description` and `content`, **Then** `spiti` transparently promotes it to `groceries/buy-olive-oil/identify-distributors.md`, writes `# Identify distributors` + single-line YAML frontmatter + content, and rewrites the parent line to `- [ ] [buy-olive-oil/identify-distributors.md]` (or `- [x] ...` if `checked: true`).
3. **Given** a note containing both inline and file-backed items, **When** an agent patches `"groceries/things-to-buy/buy-milk": { "checked": true }` and `"groceries/things-to-buy/buy-cheese": { "delete": true }`, **Then** both succeed using the exact same syntax regardless of storage backing, without requiring any hash.
4. **Given** a multi-note tree write where one target note has `lock: true`, **When** `spiti edit --json` executes, **Then** the entire tree write is rejected atomically with zero orphan child files or broken parent links left behind.

---

### User Story 2 - Structured `spiti read --json` & Concurrent-Safe Edits (Priority: P1)

As a household agent collaborating with humans on iOS/Mac, I want `spiti read <path> --json` to return the structured tree (typed frontmatter properties, blocks, and deterministic parse-time slugs without hashes) and I want concurrent human edits (including iOS checklist auto-sort) to merge cleanly or surface an explicit conflict without ever silently losing work.

**Why this priority**: Humans actively check off items in Spiti+ on iOS/Mac (which reorders checked items to the bottom of a checklist via `toggleAndSortChecklist`). Structural AST edits must survive auto-sort, and daemon reads must never capture mid-typing partial bursts or lose unreconciled disk edits.

**Independent Test**: Read `groceries` via `spiti read groceries --json` (shallow by default; `--depth 1` expands child content). While a human checks off `Buy milk` on iOS (moving it to the bottom of `Things to buy`), concurrently run `spiti edit` to check off `Buy cheese` and add `"Buy diapers"`. Verify both human and agent changes are preserved cleanly. Verify `ControlRequest::Read` waits for active paced edits (`path_locks`), and verify an unreconciled disk edit returns `conflict` rather than silently losing the agent write on the next reconcile tick.

**Acceptance Scenarios**:

1. **Given** `groceries.md` with linked Option A children, **When** an agent runs `spiti read groceries --json`, **Then** stdout returns typed JSON properties, `content` blocks, and shallow linked items (with `id`, `title`, `checked`, and child frontmatter properties, omitting child `content` unless `--depth N` is passed) and **zero** `sha256` fields.
2. **Given** an active paced typing write in progress on `groceries.md`, **When** another caller invokes `spiti read groceries`, **Then** the read waits on `path_locks` and returns the committed revision rather than an intermediate typing burst.
3. **Given** a human checks off `Buy milk` on iOS (triggering `toggleAndSortChecklist`), **When** an agent concurrently checks off `Buy cheese` and adds `"Buy diapers"` to `groceries/things-to-buy`, **Then** the AST-level edit merges cleanly and preserves both changes.
4. **Given** a note has duplicate item slugs (`buy-milk`, `buy-milk-2`) or a path segment matches both a folder/file and a section heading, **When** an agent targets the ambiguous path, **Then** `spiti edit` fails explicitly with `ambiguous` and lists the candidate targets instead of mutating the wrong item.

---

### User Story 3 - Native iOS/Mac Rendering of Title-Less Relative Links & Agent Integration (Priority: P2)

As a household member viewing agent-authored notes in Spiti+ on iPhone, iPad, or Mac, I want title-less relative file links (`- [ ] [buy-olive-oil/identify-distributors.md]`) to display the child note's `# Title` (single source of truth), never trigger duplicate auto-appended links, keep YAML frontmatter editable and `lock: true` honored, and show tappable `note_link` chips in the Agent tab and Telegram replies.

**Why this priority**: Interrogation proved that today `TodosModel` shows filename stems on unaliased links, `reconcileUnlinkedDescendants` duplicates unrecognized link forms, multi-line YAML breaks `NoteDocument.isLocked`, and `pi-manager.ts` drops `note_link` SSE events for non-`applied`/`merged` statuses.

**Independent Test**: Open a note authored by `spiti edit` in Spiti+ (and run Swift unit tests against `MarkdownBlocks`, `TodosModel`, `WorkspaceDocumentScreen`, `NoteDocument`, and `SegmentedDocumentCodec`). Verify title-less links display the child's `# Title` (e.g., `"Extra Virgin Olive Oil"` instead of `"Olive oil"`), zero duplicate links are appended on open, `lock: true` and property editing remain intact, and `household-agent` emits `note_link` SSE events and Telegram `Updated ...` links for all unified edit statuses.

**Acceptance Scenarios**:

1. **Given** a parent note containing `- [ ] [groceries/olive-oil.md]` where `groceries/olive-oil.md` starts with `# Extra Virgin Olive Oil`, **When** opened in Spiti+ (`TodosModel`, `SegmentedNoteEditor`, `WorkspaceSidebarTree`), **Then** the row renders `"Extra Virgin Olive Oil"`, links cleanly to the child note, and `reconcileUnlinkedDescendants` appends zero duplicate links.
2. **Given** a note authored by `spiti edit` with frontmatter properties (`short-description`, `assigned-to`, `due`, `severity`, `lock`), **When** parsed by iOS `NoteDocument`, **Then** `header` parses as structured (never `.opaque`), `canEditProperties` is `true`, and `isLocked` matches `lock: true`.
3. **Given** `household-agent` runs `spiti edit --json` or CLI shorthand creating/updating/deleting notes, **When** `PiSessionManager` processes the tool call and result, **Then** live activity labels and `note_link` SSE / Telegram links are emitted for every modified or created path.

---

### User Story 4 - Ergonomic CLI Shorthand for Quick Single-Note Mutations (Priority: P2)

As a household agent or operator running quick single-note edits (e.g., Telegram voice capture), I want fixed-arity CLI shorthand flags without JSON escaping or global-flag hijacking.

**Independent Test**: Run `spiti edit groceries/things-to-buy --add "Buy diapers" --add "- [ ] --group"` and `spiti edit groceries/things-to-buy/buy-milk --check` and `spiti edit groceries/things-to-buy/buy-cheese --delete`. Verify global flags (`--group`, `--socket`, `--config`, `--state-dir`) are only parsed before the subcommand, leading-dash item text is preserved verbatim, and `--prop` writes clean scalar YAML.

---

### Edge Cases

- Leading `/` on paths (`/groceries/things-to-buy`) MUST be accepted and normalized identically across `read`, `edit`, and `properties`.
- Trailing `.md` on note paths (`groceries.md`) MAY be accepted for compatibility on note-level commands, while canonical tree paths omit `.md`.
- Untitle-headed top-level lists (checklists directly under `# Title` with no `## Section`) MUST be addressable directly as `<note>/<item-slug>` (or `<note>/root/<item-slug>`).
- Indented nested sub-items and continuation prose under a checklist item MUST stay attached to their parent branch on `delete` and round-trip cleanly on `read`/`edit`.
- Non-ASCII titles (`Café`) MUST generate clean diacritic-folded Option A slugs (`cafe.md`) matching iOS `WorkspacePath.proposeChildPath` (no `-<32hex>` UUID suffixes).
- Deleting a file-backed item (`{ "delete": true }`) removes the parent list line and deletes the companion child file if it has no other incoming links (or unlinks cleanly without leaving broken references); deleting an entire note requires a matching session read baseline (or `--force`).
- `.household.json`, path traversal (`..`), and `lock: true` notes MUST always be rejected before any write occurs.
- Whole-note `content` replacement or `delete` on an existing note requires a SQLite-persisted `SPITI_SESSION_ID` read baseline (or explicit `--force` for non-session CLI scripts); structural item ops (`checked`, `add`, `replace`, `delete` on an unambiguous item, frontmatter key patches) merge safely against live state.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001 (Zero Hashes)**: `spiti read`, `spiti edit`, `spiti properties`, and their JSON responses MUST NOT expose or require SHA-256 hashes (`sha256`, `base_sha256`, `current_sha256`).
- **FR-002 (Path-Addressed Patch Map)**: `spiti edit --json [--dry-run]` MUST accept a JSON object mapping slash-separated workspace tree paths (without `.md`) to patch objects.
- **FR-003 (Reserved Structural Keys & Flat Frontmatter)**: Patch objects MUST reserve exactly 6 structural keys — `title`, `checked`, `content`, `add`, `replace`, `delete` — and map every other key directly to single-line YAML frontmatter (with `null` unsetting a frontmatter key).
- **FR-004 (Storage-Transparent Promotion)**: Items with only `title` (and `checked`) MUST be stored inline (`- [ ] Title`); items given `content` or any frontmatter key (at creation or on later edit) MUST be transparently materialized as Option A companion files (`<parent-dir>/<slug>.md`) linked from the parent via title-less relative file links (`- [ ] [<rel-path>]`).
- **FR-005 (Explicit Deletion)**: Deleting an item or note MUST require explicit `{ "delete": true }` (never `null` as the path value).
- **FR-006 (Recursive `content`)**: `content` MUST accept either a plain Markdown string or an array mixing Markdown strings and structured list blocks (`{ "checkboxes" | "bullets": "<Section Title>", "items": [...] }`), recursively supporting nested child items.
- **FR-007 (Unified Edit Engine)**: `apps/backend` MUST collapse `live_edit.rs` and `guarded_edit.rs` into a single unified edit engine enforcing `require_projection: true`, atomic multi-file tree commits, live typing/presence on open notes, `lock: true` / `.household.json` protection, and `--dry-run`.
- **FR-008 (Read Locking & Session Baselines)**: `ControlRequest::Read` MUST acquire `path_locks` before reading, accept an optional `session_id`, and persist per-session read baselines in `workspace.sqlite` (advancing cleanly after the session's own writes).
- **FR-009 (Clean Single-Line YAML Frontmatter)**: `frontmatter.rs` MUST emit unquoted YAML keys and single-line scalar values compatible with iOS `NoteDocument` (no JSON-quoted keys, no multi-line YAML lists, no `...` closing fences) and return typed JSON values on `read`.
- **FR-010 (Fixed-Arity CLI Shorthand)**: `spiti.rs` MUST parse global flags (`--config`, `--state-dir`, `--socket`, `--group`) only before the subcommand, and provide fixed-arity `spiti edit <path>` flags (`--check`, `--uncheck`, `--delete`, `--add <text>`, `--prop <k=v>`, `--unset-prop <k>`, `--title <text>`, `--replace <old> <new>`, `--dry-run`, `--force`).
- **FR-011 (iOS Title-Less Link Rendering & Dedup)**: Spiti+ iOS/Mac (`MarkdownBlocks`, `WorkspacePath`, `TodosModel`, `SegmentedDocumentCodec`, `WorkspaceDocumentScreen`) MUST recognize title-less relative links (`[relPath.md]`), render the child note's `# Title` as the single source of truth, and never duplicate-append them via `reconcileUnlinkedDescendants`.
- **FR-012 (Household Agent Integration)**: `apps/household-agent/src/pi-manager.ts` MUST extract edited/created/deleted paths from the unified `spiti edit` response for `note_link` SSE events and Telegram replies, classify `spiti edit` activity accurately (including hyphenated paths and `--json`), and update the Pi system prompt to use the new `spiti read` / `spiti edit` contract.

### Key Entities

- **TreePath**: Normalized slash-separated path (`groceries/buy-olive-oil/steps/identify-distributors`) resolving left-to-right across workspace folders/notes, section headings, and list items.
- **NodePatch**: Flat JSON object with up to 6 reserved structural keys (`title`, `checked`, `content`, `add`, `replace`, `delete`) plus arbitrary single-line scalar frontmatter properties.
- **DocumentOutline**: Parsed representation of a Spiti+ Markdown note (frontmatter properties, H1 title, prose blocks, heading-scoped checklist/bullet sections with branch-preserving nested items and deterministic parse-time slugs).
- **SessionBaseline**: SQLite-persisted `(session_id, path, revision_vv_or_content_hash_internal, updated_at_ms)` record used internally by the daemon for optimistic concurrency without ever exposing hashes to callers.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Zero occurrences of `sha256` or `base_sha256` appear in `spiti read --json`, `spiti edit`, `spiti properties`, or `pi-manager.ts` agent prompt/tool contracts.
- **SC-002**: Creating the 3-level `groceries` hierarchy (inline item, property-bearing child, and nested 4-step child), promoting `identify-distributors` with notes, and checking/deleting items completes in 3 concise JSON calls with 0 manual file/link/frontmatter wiring by the agent.
- **SC-003**: 100% of verified adversarial failure cases from the design interrogation (iOS auto-sort concurrent merge, paced-edit read race, unreconciled disk edit protection, atomic locked-tree rollback, global flag hijacking, title-less link dedup/title rendering, single-line YAML `NoteDocument.isLocked`, and `pi-manager.ts` `note_link` emission) are covered by passing Rust, Swift, and Node tests.
- **SC-004**: `python3 apps/ios/scripts/check-ios-guardrails.py`, `cargo test --locked --workspace`, Swift tests, and `apps/household-agent` tests all pass cleanly.
