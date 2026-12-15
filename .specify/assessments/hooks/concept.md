# Concept: Spiti+ Hooks

- **Slug**: hooks
- **Created**: 2026-12-15
- **Recommended option**: Option A — Event-Driven Hook Engine in `spiti daemon` + `spiti hooks` CLI

## Options

### Option A — Event-Driven Hook Engine in `spiti daemon` + `spiti hooks` CLI
- **Sketch**: Expose `CheckpointStore`'s existing `RoomChangeLog` publicly from `notes-peer` so `spiti daemon` subscribes directly to every synced and local room change. Add a declarative `hooks` configuration (in `config.json` or `hooks.json`) with per-hook `enabled`, `group`, `events` (`note.created`, `note.updated`, `note.deleted`), `paths` globs, `frontmatter` filters (exact match or key-presence `*`), `debounce_secs`, `timeout_secs`, `ignore_local`/`ignore_agent_edits` loop guards, and an explicit `command: [exe, args...]` array. When a settled note change matches, the daemon spawns the command asynchronously with a structured JSON event on stdin and `SPITI_*` metadata env vars, recording privacy-safe execution records (`hooks.log.jsonl`) inspectable via `spiti hooks list`, `spiti hooks test`, and `spiti hooks log`.
- **Appetite**: small–medium (2–3 days)
- **Trade-offs**: Works seamlessly for edits made on iPhone, iPad, Mac Catalyst, and disk (everything syncs through `spiti daemon`); zero iOS sandbox restrictions; zero polling overhead; strict Constitution compliance (explicit scope, pause toggle, no shell injection, privacy-safe logs).
- **Rabbit holes**: Building a Turing-complete workflow DSL, templating engine, or remote HTTP webhook delivery retry queue in v1.

### Option B — External Filesystem Watcher (`fswatch` / `launchd` WatchPaths) on `~/spiti/groups/*/markdown`
- **Sketch**: Rely on macOS filesystem watchers observing the Markdown mirror folder and running scripts when `.md` files change on disk.
- **Appetite**: small (1 day)
- **Trade-offs**: Zero code changes in Spiti+, but **cannot distinguish human edits from daemon/agent edits** (guaranteed feedback loops), lacks Loro author/session provenance, cannot see group names or clean delete vs. rename events, and risks firing on partial mirror writes.
- **Rabbit holes**: Fragile heuristic loop detection and race conditions with `FolderProjection`.

## Recommendation

Choose **Option A — Event-Driven Hook Engine in `spiti daemon` + `spiti hooks` CLI**. Having direct access to `CheckpointStore`, `RoomChangeLog`, `Catalog`, `People`, `Frontmatter`, and Loro commit provenance (`author`, `is_local_device`, `agent_session_id`) makes loop prevention, debounce, and frontmatter filtering rock-solid—impossible with external filesystem watchers.

## Out of Scope (for the recommended option)

- Running hooks on iOS/iPadOS devices directly.
- In-app SwiftUI hook editor UI in v1 (configuration is clean JSON in `~/.spiti/daemon/config.json` + CLI inspection/testing via `spiti hooks`).
- Multi-step DAG workflows, HTTP webhook delivery, or built-in LLM execution.

## Assumptions to Validate

- `std::process::Command` inside `tokio::task::spawn_blocking` (with timeout enforcement) avoids needing to modify `Cargo.lock` / Bazel `crate_universe` for `tokio`'s `process` feature while remaining fully non-blocking on the Tokio runtime.
- `CheckpointStore::change_log()` emits deltas for both `save_from_peer` (remote P2P sync) and `save_with_projection` (local disk/CLI edits).
