# Tasks: Hook Palette Command Dispatch & Event Context

## Phase 1: Core Plugin API & Notes Peer Contract

- [X] T001 Add `CommandInvocationContext` (`Editor` | `HookEvent`), `parse_canonical_plugin_command_id`, and `PluginNoteActionContext.invocation_context` in `crates/spiti-plugin-api/src/lib.rs` with unit tests; update `plugins/pad/rust/src/lib.rs` test literals.
- [X] T002 Add `LocalNotes::invoke_plugin_note_action_with_context` in `crates/notes-peer/src/plugins/ffi.rs` (delegating existing `invoke_plugin_note_action` to it with `None`).
- [X] T003 Reuse `spiti_plugin_api::parse_canonical_plugin_command_id` in `apps/backend/src/bin/spiti_commands/open.rs`.

## Phase 2: Mosaico Plugin Event Context Rendering

- [X] T004 Update `ActionRenderContext` and `format_spiti_context_envelope` in `plugins/mosaico/rust/src/actions.rs` so `<spiti-context>` branches solely on `CommandInvocationContext` (`Editor` vs `HookEvent`), with unit tests.
- [X] T005 In `plugins/mosaico/rust/src/lib.rs` (`send-action`), normalize interactive `selection`/`selection_offset` payload fields into `CommandInvocationContext::Editor` when `ctx.invocation_context` is `None`, forward `ctx.invocation_context` into `ActionRenderContext`, and add unit tests for both `Editor` and `HookEvent`.

## Phase 3: Unified Hook Action, Shared IPC Wire Contract, and In-Process Dispatch (`spiti-host` + CLI)

- [X] T006 Replace `HookAction::PluginAction` / `HookPluginAction` with `HookAction::AppCommand(HookAppCommand)`, `HookContextField`, `HOOK_MUTABLE_JSON_KEYS`, and `needs_body()` / `needs_diff()` in `crates/spiti-host/src/config.rs`; update `crates/spiti-host/src/hook_store.rs` (`merge_hook_json_preserving_unknown`) to consume `HOOK_MUTABLE_JSON_KEYS` and test `command` <-> `app_command` switching.
- [X] T007 Add typed `MacUiCommandRequest`, `MacUiRunParams`, `MacUiCommandResponse` (with `unavailable: bool`), `dispatch_ui_run_command`, and an interior-mutable `Arc<RwLock<Option<Arc<dyn MacUiCommandBridge>>>>` slot on `MacControlHostServer` in `crates/spiti-host/src/mac_ipc.rs`; reuse the typed wire structs in `apps/backend/src/bin/spiti_commands/open.rs`.
- [X] T008 Wire the shared `ui_command_bridge` slot through `GroupManager` (`crates/spiti-host/src/daemon.rs`) into `HookWatcher` (`crates/spiti-host/src/hooks.rs`).
- [X] T009 Implement single-pass `render_hook_arguments` and `build_hook_invocation_context` in `crates/spiti-host/src/hooks.rs`; set `ctx.diff = None` on `HookEvent::NoteCreated` and skip `unified_line_diff` when no hook has `needs_diff()`; update `execute_hook` to dispatch `plugin.*` in-process with `HOOK_LOOPBACK_SESSION_ID` + `CommandInvocationContext::HookEvent` and non-plugin commands via `dispatch_ui_run_command` (returning `unavailable` when absent or `unavailable: true`).
- [X] T010 Update `apps/backend/src/bin/spiti.rs` (`spiti hooks list` + `run_hooks_test`), `apps/backend/tests/spiti_headless_host.rs`, and all `crates/spiti-host` tests for `HookAction::AppCommand` and the updated `execute_hook` signature.

## Phase 4: Mac Catalyst Native UI & Bridge Wiring

- [X] T011 Update `apps/ios/Spiti/MacAppCommandServer.swift`, `MacControlHostBridge.swift`, `SpitiApp.swift`, and `WorkspacePool.swift` to share `SwiftMacUiCommandBridge` with `MacControlHostServer`, support `MacAppRunCommand.arguments` via `.parameterizedCommand`, and return structured `unavailable: true` responses.
- [X] T012 Update `apps/ios/Spiti/MacHooksSettingsClient.swift` to replace `HookPluginActionModel` with `HookAppCommandModel`, `HookContextFieldKind`, and `listCommands()` RPC.
- [X] T013 Pass `pluginHost: store.pluginHost` from `apps/ios/Spiti/SettingsView.swift` into `MacHooksSettingsView.swift`; upgrade `MacHooksSettingsView.swift` with native `App Command` picker sheet (`.sheet` + `NavigationStack` + `List` + `.searchable`, merging daemon `ListCommands` + `WorkspaceCommandRouter` descriptors), composable parameter controls via `SpitiPluginHost` (`Menu` + `TextField` supporting `{event.*}` bindings), `Event Context` toggles (`Toggle`), and `Shell Command`-only `Include Diff`/`Include Body` toggles.
- [X] T014 Update `apps/ios/SpitiTests/MacHooksSettingsTests.swift` with `HookAppCommandModel` round-trip tests and positive `UIHostingController` runtime UIKit hierarchy tests for both the Hook Editor and Command Picker sheet.

## Phase 5: Verification, Audits, and Delivery

- [X] T015 Run `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...`.
- [X] T016 Rebuild `NotesPeer.xcframework` via `apps/ios/scripts/build-notes-peer.sh`, run `python3 apps/ios/scripts/check-ios-guardrails.py`, and run `tools/xcode-verify` for `SpitiTests/MacHooksSettingsTests`.
- [X] T017 Run mandatory `after_implement` audits (`architecture-audit`, `native-ui-audit`, `interrogate`) and fix any findings.
- [X] T018 Merge verified branch to `master` (rebasing on `origin/master` if `@cliff-531-agy`'s `remove-hook-socket` landed), push, clean up worktree with `tools/worktree-rm`, and run `/deploy`.
