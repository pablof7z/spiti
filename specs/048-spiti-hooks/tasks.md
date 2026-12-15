# Tasks: Spiti+ Hooks

- [x] **T001**: Expose `pub RoomDelta`, `pub RoomChangeLog` (`current_seq`, `since`, `subscribe`), and `pub fn CheckpointStore::change_log()` in `crates/notes-peer/src/checkpoint.rs`.
- [x] **T002**: Add `HookEvent`, `HookConfig`, `hooks_enabled`, `hooks`, `hooks_log_path`, and optional `hooks.json` loading + validation to `apps/backend/src/config.rs`.
- [x] **T003**: Implement `apps/backend/src/hooks.rs` (glob matcher, frontmatter matcher, debounced `RoomChangeLog` watcher with startup snapshot and loop prevention, bounded async `Command` executor with timeout, privacy-safe JSONL logger, and unit/integration tests).
- [x] **T004**: Wire `spawn_group_hook_watcher` into `RunningGroup` in `apps/backend/src/daemon.rs` and expose `pub mod hooks;` in `apps/backend/src/peer.rs`.
- [x] **T005**: Add `spiti hooks list`, `spiti hooks test`, and `spiti hooks log` subcommands to `apps/backend/src/bin/spiti.rs`.
- [x] **T006**: Write `specs/048-spiti-hooks/mosaico-recipe.md` with a ready-to-use Mosaico reply hook configuration and helper script example.
- [x] **T007**: Run `tools/bazelw build //...`, `tools/bazelw test //...`, and `tools/bazelw build --config=fmt-check //...`.
