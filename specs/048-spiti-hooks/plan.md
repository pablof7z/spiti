# Implementation Plan: Spiti+ Hooks

**Branch**: `048-spiti-hooks` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

## Technical Design

### 1. Public Room Change Stream (`crates/notes-peer/src/checkpoint.rs`)
- Make `RoomDelta` and `RoomChangeLog` `pub`, along with `RoomChangeLog::current_seq()`, `RoomChangeLog::since(after_seq)`, and `RoomChangeLog::subscribe()`.
- Make `CheckpointStore::change_log(&self) -> Arc<RoomChangeLog>` `pub`.
- Re-export `RoomChangeLog` and `RoomDelta` from `crates/notes-peer/src/lib.rs` (or access via `notes_peer::checkpoint::{RoomChangeLog, RoomDelta}`).
- Zero behavioral change to existing sync or persistence paths; strictly widens visibility on an existing battle-tested primitive.

### 2. Hook Configuration (`apps/backend/src/config.rs`)
- Add `HookEvent` enum (`NoteCreated`, `NoteUpdated`, `NoteDeleted` serialized as `"note.created"`, `"note.updated"`, `"note.deleted"`).
- Add `HookConfig` struct with serde defaults (`enabled = true`, `events = [NoteUpdated]`, `ignore_local = true`, `ignore_agent_edits = true`, `debounce_secs = 3`, `timeout_secs = 30`, `include_body = false`, `paths = []`, `frontmatter = {}`) and Saved View query fields (`where`, `view_as`, `view_path`, `time_zone`, `as_member`) matching `specs/039-spiti-cli-search/contracts/search.md`.
- Add `hooks_enabled: bool` (default `true`) and `hooks: Vec<HookConfig>` (default `[]`) to `DaemonConfig` and `ResolvedConfig`, plus `hooks_log_path: PathBuf` (`<config_dir>/hooks.log.jsonl`).
- Also load optional `<config_dir>/hooks.json` (JSON array of `HookConfig`) if it exists, appending to `hooks` so users can manage hooks separately from `config.json`.
- Validate hook configs on load (non-empty `id`, unique `id`, non-empty `command`, `timeout_secs >= 1`, `where` and `view_path` mutually exclusive, `where` is JSON object or array, `view_as` in `notes|todos|calendar|contacts|kanban`, `as_member` valid UUID).

### 3. Hook Engine (`apps/backend/src/hooks.rs`)
- **Saved View query evaluation (`evaluate_search_query`)**: Primary matching mechanism for hooks specifying `where` or `view_path`. Invokes `spiti-search-engine` (`SPITI_SEARCH_ENGINE` env override or sibling binary beside `spiti`) inside `tokio::task::spawn_blocking` with threaded stdin writes, chunked stdout/stderr draining, and a 10-second timeout. Passes `group_id`, `memberId`, `members` (from `peer.roster()`), `notes` (the target note plus the `view_path` note from `CheckpointStore` when distinct), `view`, `viewPath`, `extraText: null`, and `timeZone`. Matches iff `matchingNotePaths` contains the target note path (case-insensitive). On engine error, appends a privacy-safe `status: "search_error"` record to `hooks.log.jsonl` and skips the hook.
- **Fast pre-filters**: `evaluate_hook` runs synchronous checks (`enabled`, `group`, `events`, `ignore_local`, `ignore_agent_edits`, optional `paths` globs supporting `*`/`**`/`?`, optional `frontmatter` exact/`*` rules) before invoking `spiti-search-engine`.
- **Deleted note evaluation**: `KnownNoteState` retains `last_markdown` so `note.deleted` hooks with `where` / `view_path` can still evaluate against the note's last content while keeping `HookPayload.body` omitted unless `include_body: true`.
- **Event payload (`HookPayload`)**:
  ```json
  {
    "hook_id": "mosaico-reply",
    "event": "note.updated",
    "group_id": "...",
    "group_name": "Personal",
    "group_slug": "personal",
    "path": "projects/spiti/ideas/hooks.md",
    "file_path": "/Users/.../spiti/groups/personal/markdown/projects/spiti/ideas/hooks.md",
    "timestamp_ms": 1797360000000,
    "content_sha256": "...",
    "author_id": "...",
    "author_name": "Pablo",
    "agent_session_id": null,
    "is_local_device": false,
    "added_lines": 2,
    "removed_lines": 0,
    "frontmatter": { "mosaico": "@tango-agy", "status": "needs-decision" }
  }
  ```
  (`"body"` is only serialized when `hook.include_body == true`.)
- **Environment variables**: `SPITI_HOOK_ID`, `SPITI_EVENT`, `SPITI_GROUP`, `SPITI_GROUP_ID`, `SPITI_NOTE_PATH`, `SPITI_NOTE_FILE`, `SPITI_AUTHOR`, `SPITI_CONTENT_SHA256`, plus `SPITI_FM_<UPPER_SNAKE_KEY>` for scalar frontmatter keys (sanitized to `[A-Z0-9_]`).
- **Watcher loop (`spawn_group_hook_watcher`)**:
  - Snapshots initial `Catalog` (`Uuid -> path`) and `content_sha256` per note on startup so daemon restart never triggers storms.
  - Subscribes to `store.change_log().subscribe()` and drains `change_log.since(cursor)`.
  - For each changed `note/<uuid>` or `CATALOG_ROOM` delta, records `(note_uuid, is_local_delta, deadline = now + min_debounce)` in a pending map.
  - When a note's debounce deadline expires, reads the latest note state + catalog + people + `extract_note_changes_with_limit(..., 1)` under a brief `CheckpointStore` lock, determines `NoteCreated` / `NoteUpdated` / `NoteDeleted`, checks `content_sha256` dedup, evaluates every matching `HookConfig`, and spawns bounded-concurrency execution tasks.
- **Safe executor (`execute_hook`)**:
  - Uses `std::process::Command::new(&cmd[0]).args(&cmd[1..])` inside `tokio::task::spawn_blocking` (no `Cargo.lock` changes needed!), pipes JSON payload to stdin, enforces `timeout_secs` (kills child on timeout), captures exit code & stderr snippet (truncated to 512 bytes), and appends a privacy-safe `HookLogEntry` to `hooks.log.jsonl`.

### 4. Daemon & CLI Integration
- `apps/backend/src/daemon.rs`: Start `spawn_group_hook_watcher` inside `RunningGroup::start` when `config.hooks_enabled && !config.hooks.is_empty()` and abort it on `RunningGroup::stop`.
- `apps/backend/src/bin/spiti.rs`: Add `spiti hooks list [--json]`, `spiti hooks test <HOOK_ID> --group <GROUP> --path <PATH> [--event ...] [--dry-run]`, and `spiti hooks log [--limit N] [--json]`.
- `apps/backend/BUILD.bazel` / `apps/backend/src/peer.rs`: Register `pub mod hooks;` and include `src/hooks.rs` in Bazel build targets if explicitly listed.

### 5. Verification
- `tools/bazelw build //...`
- `tools/bazelw test //...` (including unit & end-to-end tests in `apps/backend/src/hooks.rs`: globbing, frontmatter matching, loop suppression, debounce coalescing, timeout kill, JSON stdin delivery, privacy-safe log writing, CLI `hooks list/test/log`).
- `tools/bazelw build --config=fmt-check //...`
