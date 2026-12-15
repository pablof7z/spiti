# Feature Specification: Spiti+ Hooks

**Feature Branch**: `048-spiti-hooks`  
**Created**: 2026-12-15  
**Status**: Approved for Implementation  
**Input**: Assessment `.specify/assessments/hooks/decision.md` (verdict: `go`)

## User Scenarios & Testing

### User Story 1 — Trigger a Mosaico Hook When a User Replies to a Plan/Review Note (Priority: P1)
As Pablo, when I edit or reply to a plan or review note in Spiti+ (on iPhone, iPad, or Mac) that has `mosaico` frontmatter (e.g., `mosaico: "@tango-agy"`), `spiti daemon` detects the synced note update, waits for my typing burst to settle, matches my configured hook rule, and invokes my configured command with structured JSON metadata on stdin so the Mosaico agent wakes up automatically.

**Acceptance Scenarios**:
1. **Given** a hook is configured for `group: "personal"`, `events: ["note.updated"]`, and a Saved View `where` expression (e.g., `{"all": [["path", "under", "projects"], ["property:mosaico", "exists"]]}`) or a Saved View note via `view_path`, **When** a remote edit arrives for `projects/spiti/ideas/hooks.md` containing `mosaico: "@tango-agy"`, **Then** after `debounce_secs` of quiet time the hook executes once with JSON on stdin containing `hook_id`, `event`, `group`, `path`, `file_path`, `author`, `frontmatter`, `added_lines`, `removed_lines`, `content_sha256`, and `timestamp_ms`.
2. **Given** rapid successive edits arrive over 2 seconds while typing, **When** `debounce_secs` is 3, **Then** the hook fires only once after 3 seconds of quiet time with the latest note state.
3. **Given** a note does not match the hook's `group`, `events`, `where` / `view_path` query, or optional fast-path `paths` / `frontmatter` filters, **Then** the hook does not execute.

### User Story 2 — Prevent Agent↔Hook Feedback Loops (Priority: P1)
As an operator, when a coding agent edits a note via `spiti edit` (on the daemon) or records an `agent_session_id` commit, hooks with default settings (`ignore_local: true`, `ignore_agent_edits: true`) do NOT fire, preventing infinite notification loops.

**Acceptance Scenarios**:
1. **Given** `ignore_local: true` (default), **When** `spiti edit` updates a matching note through the daemon's control socket, **Then** the hook is skipped.
2. **Given** `ignore_agent_edits: true` (default), **When** a remote commit carries an `agent_session_id`, **Then** the hook is skipped.
3. **Given** `spiti daemon` restarts, **Then** existing unchanged notes do not re-trigger hooks.

### User Story 3 — Inspect, Pause, Test, and Audit Hooks via CLI (Priority: P1)
As an operator, I can pause all hooks or individual hooks, list configured hooks, dry-run or live-test a hook against a note, and inspect recent privacy-safe hook execution logs.

**Acceptance Scenarios**:
1. `spiti hooks list [--json]` displays configured hooks, their `enabled` state, global `hooks_enabled` flag, group/query (`where` / `view_path`)/path/frontmatter filters, and command.
2. `spiti hooks test <HOOK_ID> --group <GROUP> --path <PATH> [--dry-run]` evaluates the hook (including `where` / `view_path` via `spiti-search-engine`) against the note, prints whether it matched (or any search error) and the exact JSON payload, and (unless `--dry-run`) executes the command and prints exit code + duration.
3. `spiti hooks log [--limit N] [--json]` prints recent hook execution records (`timestamp_ms`, `hook_id`, `event`, `group`, `path`, `status`, `exit_code`, `duration_ms`, `error`) without logging private note bodies.

## Requirements

- **FR-001**: Expose a public change-notification API on `notes_peer::checkpoint::CheckpointStore` (`RoomChangeLog`, `RoomDelta`, `CheckpointStore::change_log()`) so `spiti daemon` receives real-time room change notifications (with `source: Option<EndpointId>`) without polling.
- **FR-002**: Extend `DaemonConfig` (`apps/backend/src/config.rs`) with:
  - `hooks_enabled: bool` (default `true`, global pause switch per Constitution Principle I)
  - `hooks: Vec<HookConfig>` (default empty; also optionally loads `<config_dir>/hooks.json` if present, merging cleanly)
  - Each `HookConfig` defines: `id: String`, `enabled: bool` (default `true`), `group: Option<String>` (slug, name, UUID, or `"*"`), `events: Vec<HookEvent>` (`note.created`, `note.updated`, `note.deleted`; default `["note.updated"]`), primary Saved View query fields matching `specs/039-spiti-cli-search/contracts/search.md`: `where: Option<Value>` (canonical `{"all": [...]}` / `{"any": [...]}` / `[field, op, value]` expression), `view_as: Option<String>` (`notes` default, `todos`, `calendar`, `contacts`, `kanban`), `view_path: Option<String>` (path to a Saved View `.md` note in the same group; mutually exclusive with `where`), `time_zone: Option<String>` (IANA time zone for relative date rules), `as_member: Option<String>` (member UUID for `"me"` resolution, defaulting to the peer's current member ID), plus optional fast pre-filters `paths: Vec<String>` (glob patterns supporting `*`, `**`, `?`; empty matches all) and `frontmatter: BTreeMap<String, String>` (exact string match, or `"*"` for key-exists with non-empty value), `ignore_local: bool` (default `true`), `ignore_agent_edits: bool` (default `true`), `debounce_secs: u64` (default `3`), `timeout_secs: u64` (default `30`), `command: Vec<String>` (non-empty executable + args, executed directly without a shell), `include_body: bool` (default `false` — privacy by default! Only includes `body` in stdin JSON when explicitly opted in).
- **FR-003**: Implement a dedicated `apps/backend/src/hooks.rs` module with:
  - Saved View query evaluator (`evaluate_search_query`) invoking `spiti-search-engine` (`SPITI_SEARCH_ENGINE` env var or sibling binary beside `spiti`) with threaded stdin, chunked stdout/stderr draining, and a 10-second timeout; evaluates `where` / `view_path` against the changed note (and last known content on `note.deleted`) with peer roster context for `"me"` and member rules, logging privacy-safe `search_error` entries on engine failure.
  - Fast synchronous pre-filters: glob matcher (`glob_matches`) supporting `*`, `**`, `?`, and frontmatter matcher checking exact values or `"*"` non-empty presence.
  - Per-`(group_id, note_uuid)` debouncer & state tracker (tracks known catalog paths to detect `note.created` / `note.updated` / `note.deleted`, tracks `content_sha256` per note to skip no-op/duplicate fires, initializes snapshot on startup without firing).
  - Async bounded-concurrency hook runner (`tokio::sync::Semaphore`, `tokio::task::spawn_blocking` running `std::process::Command` with piped JSON stdin, safe `SPITI_*` env vars, and hard `timeout_secs` kill).
  - Privacy-safe append-only JSONL log (`<config_dir>/hooks.log.jsonl`) omitting note bodies and secrets.
- **FR-004**: Wire the hook watcher task into `RunningGroup` in `apps/backend/src/daemon.rs` when `hooks_enabled && !hooks.is_empty()`.
- **FR-005**: Add `spiti hooks list [--json]`, `spiti hooks test <HOOK_ID> --group <GROUP> --path <PATH> [--dry-run]`, and `spiti hooks log [--limit N] [--json]` subcommands to `apps/backend/src/bin/spiti.rs`.
- **FR-006**: Document a concrete, copy-pasteable Mosaico hook recipe (and helper script if helpful) in `specs/048-spiti-hooks/mosaico-recipe.md` and `projects/spiti/ideas/hooks.md`.

## Household Constitution Alignment

- **I. Household Control**: Explicit opt-in rules (`group`, `paths`, `events`, `frontmatter`), per-hook `enabled` and global `hooks_enabled` pause toggle, loop prevention (`ignore_local`, `ignore_agent_edits`).
- **II. Privacy by Default**: `include_body: false` by default; diagnostic logs (`hooks.log.jsonl`) record only metadata (hook ID, event, group, path, exit status, duration) — never note bodies or credentials.
- **III. Clear App Ownership**: Generic event hook engine lives in `spiti daemon`; Mosaico remains an external CLI invoked only by explicit user config.
- **IV. Reliable & Reversible Changes**: Hooks are read-only observers by default, deduplicated by content hash, bounded by concurrency and timeout so failures never corrupt or stall sync.
- **V. Verification on Real Workflows**: Automated Rust unit + integration tests using disposable SQLite stores, synthetic notes, and temporary mock executables verifying match, debounce, loop suppression, timeout, and `hooks.log.jsonl`.
