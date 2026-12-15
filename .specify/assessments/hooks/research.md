# Idea Research: Spiti+ Hooks

- **Slug**: hooks
- **Created**: 2026-12-15
- **Evidence confidence (overall)**: high

## Users & Demand

- Direct request from Pablo in `projects/spiti/ideas/hooks.md`: wants file-edit hooks so replying to a plan/review note in Spiti+ automatically invokes a `mosaico` command and closes the user-action → agent-action loop. — [source: Spiti+ `personal:projects/spiti/ideas/hooks.md`] (confidence: high)
- Review docs written by agents into Spiti+ (`Personal` group) already carry structured YAML frontmatter including `mosaico: "@handle"`, `session_id: "<harness>:<id>"`, and `status: needs-decision`. — [source: global user rules & `projects/spiti/ideas/renderer-backed-fenced-blocks.md`] (confidence: high)

## Prior Art

- **`spiti daemon` (`apps/backend/src/daemon.rs`, `config.rs`, `control_socket.rs`)**: Already runs persistently on macOS via launchd (`~/Library/LaunchAgents/app.pfer.spiti.daemon.plist`) with `PATH` including `/Users/pablofernandez/.local/bin` (where `mosaico` is installed), syncing every joined group over Iroh P2P into `CheckpointStore` + Markdown mirror. — [source: `apps/backend/src/daemon.rs`, `~/Library/LaunchAgents/app.pfer.spiti.daemon.plist`] (confidence: high)
- **`CheckpointStore::change_log` (`crates/notes-peer/src/checkpoint.rs:25-110, 468-549`)**: Every CRDT mutation—both remote P2P sync (`save_from_peer` with `source = Some(remote_endpoint)`) and local CLI/disk writes (`save_with_projection` with `source = None`)—already records a `RoomDelta` into `RoomChangeLog` and notifies a `tokio::sync::watch::Sender<u64>`. Currently `pub(crate)`; exposing a public subscription API provides zero-polling real-time event delivery to `spiti daemon`. — [source: `crates/notes-peer/src/checkpoint.rs`, `crates/notes-peer/src/group_mobile.rs:1556-1640`] (confidence: high)
- **Author & Agent Session Provenance (`crates/notes-peer/src/history.rs`)**: `extract_note_changes_with_limit` already extracts `author_id`, `author_name`, `agent_session_id` (from `"agent-session:<id>:<title>"` Loro commit messages), `is_local_device`, `added_lines`, `removed_lines`, `markdown`, and `previous_markdown`. — [source: `crates/notes-peer/src/history.rs:117-306`] (confidence: high)
- **Prior assessment `.specify/assessments/spiti-mosaico-agent/`**: Previously reached `needs-clarification` for a bespoke agent gateway, highlighting Constitution Principle II (do not leak private household notes to public-read relays) and discrete turn delivery. A general-purpose daemon hook engine cleanly decouples Spiti+ from any specific agent runtime while letting users opt-in specific groups/paths/frontmatter filters to Mosaico commands. — [source: `.specify/assessments/spiti-mosaico-agent/decision.md`] (confidence: high)

## Market & Context

- Today, after Pablo replies to a plan or review doc in Spiti+ (from iPhone, iPad, or Mac), he must manually switch to a terminal or Mosaico chat and tell the agent to re-read the note. — [source: `projects/spiti/ideas/hooks.md`] (confidence: high)
- Running hooks in `spiti daemon` (rather than iOS) means edits made on iPhone or iPad automatically trigger the Mac-side hook as soon as Iroh syncs the CRDT update—no iOS sandboxing or background-execution limits. — [source: codebase architecture] (confidence: high)

## Data & Constraints

- **Loop prevention**: Agents edit notes via `spiti edit` → `ControlSocketServer` on the daemon (`source == None`, `is_local_device == true`, and often `agent_session_id.is_some()`). Human edits from iPhone/Mac Spiti+ arrive over Iroh P2P (`source == Some(endpoint_id)`, `is_local_device == false`, `agent_session_id == None`). Filtering local/agent edits by default prevents infinite loops. — [source: `apps/backend/src/control_socket.rs`, `crates/notes-peer/src/history.rs`] (confidence: high)
- **Typing bursts**: Live CRDT sync delivers continuous packets while typing; a per-`(group, note_uuid)` debounce window (e.g., 3 seconds default) is required so hooks run once per settled edit. — [source: `crates/notes-peer/src/group_mobile.rs`] (confidence: high)
- **Security & Privacy (Constitution Principles I & II)**: Hook commands MUST execute as explicit `argv` arrays (no `sh -c` string interpolation of untrusted note content/paths), pass structured JSON on stdin, support per-hook `enabled` toggles and global pause, enforce timeouts and concurrency limits, and omit note bodies from diagnostic logs. — [source: `.specify/memory/constitution.md`] (confidence: high)
- **Rust / Bazel build**: `apps/backend/Cargo.toml` does not currently enable `tokio`'s `"process"` feature in `[dependencies]`; using `std::process::Command` with piped stdin/stdout/stderr inside `tokio::task::spawn_blocking` (or adding `tokio` `"process"` feature) must build cleanly under `tools/bazelw build //...` and `tools/bazelw test //...` without breaking `Cargo.lock` / `crate_universe`. — [source: `apps/backend/Cargo.toml`, `AGENTS.md`] (confidence: high)

## Evidence Against the Idea

- Misconfigured hooks without path/group/frontmatter filters could fire noisily on every note edit or leak sensitive note metadata to external commands.
- If a hook fails silently in the background daemon, users won't know why an agent didn't wake up—so structured hook execution logs (`spiti hooks log`) and dry-run testing (`spiti hooks test`) are essential.

## Gaps & Open Questions

- None blocking; daemon-hosted hooks with argv execution, stdin JSON payload, debounce, loop prevention, and `spiti hooks list/test/log` CLI commands directly resolve all first-glance unknowns.

## Sources

- Spiti+ Personal group: `projects/spiti/ideas/hooks.md`
- Repository files: `apps/backend/src/daemon.rs`, `apps/backend/src/config.rs`, `apps/backend/src/frontmatter.rs`, `crates/notes-peer/src/checkpoint.rs`, `crates/notes-peer/src/history.rs`, `crates/notes-peer/src/group_mobile.rs`, `.specify/memory/constitution.md`, `.specify/assessments/spiti-mosaico-agent/decision.md`
