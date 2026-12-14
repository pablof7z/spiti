# Research: Hashless Path-Addressed `spiti` Tree Read & Edit API

**Feature**: `040-spiti-tree-edit` | **Date**: 2026-12-14

All design decisions below were validated against the live Rust (`apps/backend/`, `crates/notes-peer/`), Swift (`apps/ios/Spiti/`), and TypeScript (`apps/household-agent/`) codebases during adversarial interrogation.

---

## 1. Path-Keyed Patch Map vs. `ops` Array / `old`→`new` / Ephemeral Handles

- **Decision**: Use a flat JSON object mapping slash-separated workspace tree paths (omitting `.md`) to patch objects (`{ "<path>": { ... } }`), reserving 6 structural keys (`title`, `checked`, `content`, `add`, `replace`, `delete`) and mapping all other keys directly to single-line YAML frontmatter.
- **Rationale**:
  - Eliminates 64-char SHA-256 hashes and full-file `base.text`/`after.text` rewrites from agent context.
  - Makes Spiti+'s Workflowy-style Option A hierarchy the path of least resistance while hiding whether an item is currently stored as an inline `- [ ]` line or as its own `.md` file.
  - Eliminates redundant `op`, `section`, `item`, `properties`, and `[{ "markdown": ... }]` wrappers.
  - Explicit `{ "delete": true }` prevents accidental deletion from null values.
- **Alternatives considered**:
  - *Plain Markdown `old`→`new` or `apply_patch`*: Simpler parser, but forces agents to remember Option A path conventions, frontmatter rules, and manual link wiring — and forces agents to branch on whether an item is inline or file-backed.
  - *Ephemeral numeric handles (`@1`, `@2`)*: Short tokens, but agents easily off-by-one and mutate the wrong item; semantic path slugs (`groceries/things-to-buy/buy-milk`) are self-checking.
  - *Verbose `{ path: [{ op, section, item, properties, blocks }] }` array*: Solved storage transparency, but burned excessive tokens on boilerplate keys.

## 2. Title-Less Relative File Links (`- [ ] [relPath.md]`) & iOS Single-Source-of-Truth Title Rendering

- **Decision**: Emit title-less relative file links (`- [ ] [groceries/buy-cheese.md]`, `- [x] [buy-olive-oil/identify-distributors.md]`) when linking Option A child notes, and update Spiti+ iOS/Mac (`MarkdownBlocks`, `WorkspacePath`, `TodosModel`, `SegmentedDocumentCodec`) so unaliased relative links render the child note's `# Title` and never trigger duplicate auto-appends in `WorkspaceDocumentScreen.reconcileUnlinkedDescendants`.
- **Rationale**:
  - Keeping the child note's `# Title` as the single source of truth eliminates title drift between parent checklist rows and child notes.
  - Interrogation proved `MarkdownBlocks.extractLinkedWorkspacePaths` already matches `[file.md]`, whereas aliased/extensionless/nested `[[...]]` caused `reconcileUnlinkedDescendants` to append duplicate links, and `TodosModel` displayed the filename stem (`Olive oil`) instead of the child's `# Title` (`Extra Virgin Olive Oil`).
- **Alternatives considered**:
  - *Aliased Markdown links `- [ ] [Title](relPath)`*: Works on iOS today without Swift changes, but duplicates the title in two files so renaming a child note leaves stale labels in the parent.

## 3. Single-Line Scalar YAML Frontmatter Compatible with iOS `NoteDocument`

- **Decision**: Restrict `spiti`-generated YAML frontmatter (`apps/backend/src/frontmatter.rs`) to clean, unquoted keys and single-line scalar values (`key: value`), closing with `---` (never `...`, never multi-line YAML lists, never JSON-quoted keys like `"priority": null`), and put tags as body `#tags`. Decode scalar values to typed JSON on `spiti read --json`.
- **Rationale**:
  - Interrogation proved that multi-line YAML arrays (`tags:\n  - milk`), block scalars (`description: |-`), or `...` closing fences force `apps/ios/Spiti/NoteDocument.swift` into `.opaque`, which silently flips `isLocked` to `false`, disables `canEditProperties`, drops `dueDate`, and exposes raw `---` in the editor body.
  - `frontmatter.rs:161-162` currently formats keys via `serde_json::to_string(key)`, writing JSON-quoted keys that iOS ignores (`hasUnsupportedProperties = true`).
- **Alternatives considered**:
  - *Rewriting `NoteDocument.swift` to support full YAML 1.2*: Larger cross-platform scope; single-line scalar YAML matches Spiti+'s existing native Properties UI and avoids risking regressions in iOS frontmatter editing.

## 4. Concurrency Without Hashes: AST-Level Item Ops + SQLite Session Baselines + `path_locks`

- **Decision**:
  - Apply structural item operations (`checked`, `add`, `delete` on unambiguous items, single-key frontmatter patches) directly at the parsed outline/AST level against live state, failing explicitly with `ambiguous` on duplicate slugs or folder/section collisions.
  - Persist internal per-session read baselines `(session_id, path, content_sha256_internal, updated_at_ms)` inside `workspace.sqlite` (never exposed to callers) to guard whole-note `content` replacement and whole-note `delete` (with `--force` escape hatch for one-off non-session CLI calls). Advance the session's baseline automatically after each write by that session.
  - Acquire `path_locks` inside `ControlRequest::Read` before reading so concurrent reads never capture mid-typing partial bursts from `commit_live_note_steps`.
- **Rationale**:
  - Interrogation proved iOS `MarkdownBlocks.toggleAndSortChecklist` reorders checked items to the bottom of a checklist, which causes line-based `live_edit::three_way_merge` to falsely return `Conflict` on disjoint concurrent `--add`/`--set` edits. AST-level item ops merge cleanly across auto-sort.
  - Interrogation proved `ControlRequest::Read` currently bypasses `path_locks` (capturing 5-line partial bursts out of 60 lines) and has no `session_id` or SQLite persistence across daemon restarts.
- **Alternatives considered**:
  - *Keeping line-based 3-way merge*: Fails routinely whenever a human checks an item in Spiti+ iOS.
  - *Short monotonic integer `rev`*: Still forces agents to pass revision bookkeeping tokens on every call, whereas AST-level ops + internal SQLite session baselines need zero tokens.

## 5. Collapsing `live_edit.rs` and `guarded_edit.rs` with Atomic Multi-File Commits & `require_projection: true`

- **Decision**: Consolidate `apps/backend/src/live_edit.rs` and `apps/backend/src/guarded_edit.rs` into one unified edit engine (`apps/backend/src/tree_edit.rs` + `outline.rs`) that:
  1. Validates all target paths, `lock: true` guards, `.household.json` / traversal protections, and projection freshness (`require_projection: true`) **before** committing.
  2. Commits multi-file tree creations/promotions atomically via `notes_peer` (`apply_workspace_changes`) so a locked or conflicting note never leaves orphan child files or broken parent links.
  3. Emits live collaborator presence, moving cursor, and progressive typing bursts on open notes, and supports `--dry-run`.
  4. Uses clean diacritic-folded Option A child slugs matching iOS `WorkspacePath.proposeChildPath` (fixing Rust `WorkspacePath::child` which currently drops non-ASCII letters and appends `-<32hex>.md`).
- **Rationale**:
  - Interrogation proved `live_edit.rs` currently passes `require_projection: false` (returning `"applied"` on an unreconciled disk edit and then losing the write on the next `reconcile_files()` tick) and commits multi-file batches note-by-note (leaving orphan children when a parent or sibling is `locked`).

## 6. CLI Argument Parsing & `household-agent` Alignment

- **Decision**:
  - Parse global CLI flags (`--config`, `--state-dir`, `--socket`, `--group`) **only before** the subcommand in `apps/backend/src/bin/spiti.rs` so literal item text like `"--group"` is never hijacked.
  - Expose fixed-arity CLI shorthand (`spiti edit <tree-path> --check | --uncheck | --delete | --add <text> | --prop <k=v> | --unset-prop <k> | --title <text> | --replace <old> <new>`) compiling to the exact same `NodePatch` map.
  - Update `apps/household-agent/src/pi-manager.ts` (`extractEditedPathsFromToolResult`, `classifyToolActivity`, `buildSystemPrompt`) so all unified edit statuses (`applied`, `created`, `updated`, `deleted`), hyphenated paths, and `spiti edit --json` emit `note_link` SSE events and Telegram `Updated ...` links, and Pi reads workspace notes through `spiti read`.
- **Rationale**:
  - Interrogation proved `spiti.rs:74-109` steals `--group`/`--socket` from anywhere in `argv`, and `pi-manager.ts` drops `note_link` SSE events for `created`/`replaced`/`updated` statuses and fails activity regex matching on hyphenated filenames or `spiti edit --json`.
