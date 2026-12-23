# Implementation Plan: Hook Palette Command Dispatch & Event Context

**Branch**: `063-hook-palette-commands` | **Date**: 2026-12-23 | **Spec**: [spec.md](spec.md)

## Summary

Unify Spiti+ hook command execution with the command palette / unified command registry by replacing `HookAction::PluginAction` with `HookAction::AppCommand`, adding a single `CommandInvocationContext` (`Editor` | `HookEvent`) in `spiti-plugin-api`, implementing single-pass event argument binding and hook-controlled context selection in `spiti-host`, wiring startup-order-safe in-process UI command dispatch over a shared typed `MacUiCommandBridge` wire primitive, updating `plugins/mosaico` to render `CommandInvocationContext` through one formatter, and upgrading `MacHooksSettingsView` to a native SwiftUI composable command editor.

## Technical Context

- **Languages / Targets**: Rust (`spiti-plugin-api`, `notes-peer`, `spiti-host`, `plugins/mosaico`, `plugins/pad`, `apps/backend`), Swift/SwiftUI (`apps/ios/Spiti`, `apps/ios/SpitiTests`).
- **Build & Test**: `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...` for host Rust; `apps/ios/scripts/build-notes-peer.sh` for XCFramework + UniFFI Swift bindings; `python3 apps/ios/scripts/check-ios-guardrails.py`; `tools/xcode-verify` for `SpitiTests`.
- **Constraints**: Zero dual-path shims (delete `HookAction::PluginAction` and migrate all callers/tests in the same wave); zero hardcoded plugin IDs in core (`spiti-host` / `apps/ios/Spiti`); real native SwiftUI/UIKit controls only; no subprocess spawning or Unix socket round-trip for in-process UI dispatch.

## Constitution Check

- **Household Control**: `HookAppCommand.activate` defaults to `false`; global/per-rule pause gates execution.
- **Privacy by Default**: `unified_line_diff` is skipped on `note.created` and whenever no active hook has `needs_diff()`. Only the explicitly selected `HookContextField` values are attached to `CommandInvocationContext::HookEvent`; `HookLogEntry` omits bodies and diffs.
- **Clear App Ownership**: Single owner per concern (see Boundary Table below).
- **Reliable & Reversible Changes**: `HOOK_LOOPBACK_SESSION_ID` (`"hook-loopback"`) is stamped on hook-invoked plugin actions so `parse_commit_attribution` resolves `EditOrigin::HookLoopback`; UI commands return structured `unavailable: true` and fail fast when no window/UI bridge exists.

## Architecture & Single Owning Boundaries

| Concern | Single Owning Boundary | Why No Special Case / Dual Path Is Needed |
| --- | --- | --- |
| Canonical plugin command ID parsing (`plugin.<id>.<action>`) | `spiti_plugin_api::parse_canonical_plugin_command_id` | Shared by `spiti-host` hooks and `apps/backend` `spiti run`; deletes duplicate parser in `open.rs`. |
| Invocation context contract (`Editor` vs `HookEvent`) | `spiti_plugin_api::CommandInvocationContext` on `PluginNoteActionContext` | Single typed envelope for both interactive omnibar and headless hooks. Interactive `selection`/`selection_offset` JSON fields are normalized into `CommandInvocationContext::Editor` at plugin ingress (`plugins/mosaico/rust/src/lib.rs`) so `format_spiti_context_envelope` branches solely on `CommandInvocationContext`. |
| Hook action schema, validation & mutable-key cleanup list | `spiti_host::config::{HookAction::AppCommand, HookAppCommand, HookContextField, HOOK_MUTABLE_JSON_KEYS}` | Replaces `HookAction::PluginAction` outright. `hook_store.rs::merge_hook_json_preserving_unknown` consumes `HOOK_MUTABLE_JSON_KEYS` (including `"command"`, `"app_command"`, `"plugin_action"`) so switching action variants strips mutually exclusive keys cleanly. |
| Event argument binding & context slicing | `spiti_host::hooks::{render_hook_arguments, build_hook_invocation_context}` | Pure single-pass scanner and field filter in `spiti-host`; `note.created` sets `ctx.diff = None`; `unified_line_diff` is skipped when no hook has `needs_diff()`. |
| Typed `MacUiCommandBridge` wire protocol & startup-order-safe slot | `spiti_host::mac_ipc::{MacUiCommandRequest, MacUiRunParams, MacUiCommandResponse, dispatch_ui_run_command}` + `Arc<RwLock<Option<Arc<dyn MacUiCommandBridge>>>>` | Single typed JSON wire contract shared by `spiti_host::hooks::execute_hook` and `apps/backend/src/bin/spiti_commands/open.rs`. Interior-mutable bridge slot in `ControlHostState` → `GroupManager` → `HookWatcher` works regardless of `MacAppCommandServer` vs `MacControlHostBridge` startup order. |
| Multi-argument UI run dispatch & structured `unavailable` | `MacAppCommandServer.swift` (`MacAppRunCommand.arguments`, `MacAppCommandResponse.unavailable`) + `WorkspacePool.swift` (`handleRunCommand`) | Preserves `arguments` alongside `path`, dispatches `.parameterizedCommand` when bound arguments exist, and returns `unavailable: true` for zero-window / `.unavailable(reason)` states. |
| `<spiti-context>` rendering for Mosaico Actions | `plugins/mosaico/rust/src/actions.rs::format_spiti_context_envelope` | Single formatter branching only on `CommandInvocationContext` (`Editor` vs `HookEvent`). |
| Native Hook Command Editor UI | `apps/ios/Spiti/MacHooksSettingsView.swift` + `MacHooksSettingsClient.swift` + `SettingsView.swift` | Receives `pluginHost: store.pluginHost` from `SettingsView`, merges headless `ControlRequest::ListCommands` (authoritative on `executionMode`) with `WorkspaceCommandRouter.shared.listCommandDescriptors()`, scopes `Include Diff`/`Include Body` strictly to `Shell Command` (clearing them on `App Command` save), and uses only real native SwiftUI/UIKit controls. |

## Project Structure (Affected Files)

```text
crates/spiti-plugin-api/src/lib.rs            # CommandInvocationContext, parse_canonical_plugin_command_id, PluginNoteActionContext.invocation_context
crates/notes-peer/src/plugins/ffi.rs          # LocalNotes::invoke_plugin_note_action_with_context (existing invoke_plugin_note_action delegates with None)
crates/spiti-host/src/config.rs               # HookContextField, HookAppCommand, HookAction::AppCommand (delete HookPluginAction), HOOK_MUTABLE_JSON_KEYS, needs_body/needs_diff
crates/spiti-host/src/hook_store.rs           # Use config::HOOK_MUTABLE_JSON_KEYS in merge_hook_json_preserving_unknown so command/app_command/plugin_action switch cleanly
crates/spiti-host/src/mac_ipc.rs              # MacUiCommandRequest, MacUiRunParams, MacUiCommandResponse (with unavailable: bool), dispatch_ui_run_command, shared bridge slot on MacControlHostServer
crates/spiti-host/src/daemon.rs               # GroupManager shared ui_command_bridge slot propagated to HookWatcher
crates/spiti-host/src/hooks.rs                # render_hook_arguments, build_hook_invocation_context, note.created diff=None + lazy diff, execute_hook (plugin w/ HOOK_LOOPBACK_SESSION_ID + UI bridge dispatch)
plugins/mosaico/rust/src/actions.rs           # ActionRenderContext uses CommandInvocationContext; single-path format_spiti_context_envelope
plugins/mosaico/rust/src/lib.rs               # Normalize interactive selection/selection_offset into CommandInvocationContext::Editor when ctx.invocation_context is None
plugins/pad/rust/src/lib.rs                   # Update test PluginNoteActionContext literals for invocation_context: None
apps/backend/src/bin/spiti.rs                 # Update HookAction::AppCommand formatting in `spiti hooks list` and execute_hook call in run_hooks_test
apps/backend/src/bin/spiti_commands/open.rs   # Reuse spiti_plugin_api::parse_canonical_plugin_command_id and spiti_host::mac_ipc typed wire structs
apps/backend/tests/spiti_headless_host.rs     # Update execute_hook call and verify HookAction::AppCommand end-to-end
apps/ios/Spiti/MacAppCommandServer.swift      # Expose shared MacUiCommandBridge, add MacAppRunCommand.arguments and MacAppCommandResponse.unavailable
apps/ios/Spiti/MacControlHostBridge.swift     # Forward MacUiCommandBridge to MacControlHostServer.setUiCommandBridge
apps/ios/Spiti/SpitiApp.swift                 # Wire MacAppCommandServer bridge into MacControlHostBridge
apps/ios/Spiti/WorkspacePool.swift            # Handle MacAppRunCommand.arguments via .parameterizedCommand and return .unavailable(...)
apps/ios/Spiti/SettingsView.swift             # Pass pluginHost: store.pluginHost into MacHooksSettingsView
apps/ios/Spiti/MacHooksSettingsClient.swift   # HookAppCommandModel, HookContextFieldKind, listCommands() RPC, replace HookPluginActionModel
apps/ios/Spiti/MacHooksSettingsView.swift     # Native App Command picker sheet, composable parameter controls, Event Context toggles, Shell-only include_body/include_diff
apps/ios/SpitiTests/MacHooksSettingsTests.swift # Model round-trip + UIHostingController runtime UIKit hierarchy tests
```

## Native UI Surface Contract (`apps/ios/`)

Every UI control added or updated in `MacHooksSettingsView.swift` uses real native SwiftUI/UIKit platform classes — zero hand-rolled mimics:

| Surface | Native Platform Class | Runtime Hierarchy Test |
| --- | --- | --- |
| Action mode selector (`App Command` / `Shell Command`) | `SwiftUI.Picker` (`.pickerStyle(.segmented)` → `UISegmentedControl`) | `MacHooksSettingsTests/testHookEditorAppCommandNativeControlsHierarchy` |
| Command selector trigger & searchable picker sheet | `SwiftUI.Button` + `.sheet` + `SwiftUI.NavigationStack` + `SwiftUI.List` + `.searchable` (`UICollectionView` / `UISearchBar`) | `MacHooksSettingsTests/testHookCommandPickerSheetNativeListHierarchy` |
| Composable parameter value / completion picker | `SwiftUI.Menu` + `SwiftUI.TextField` (`UITextField`) | `MacHooksSettingsTests/testHookEditorAppCommandNativeControlsHierarchy` |
| Event Context field toggles & Activate App toggle | `SwiftUI.Toggle` (`UISwitch`) inside `SwiftUI.Form` / `Section` | `MacHooksSettingsTests/testHookEditorAppCommandNativeControlsHierarchy` |

## Verification Plan

1. **Rust unit & integration tests**: `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...` covering:
   - `HookAction::AppCommand` serde round-trip, validation, and `hook_store.rs` switching between `command` and `app_command`
   - Single-pass `render_hook_arguments` (including `{event.frontmatter.<key>}` and injection-resistance)
   - `build_hook_invocation_context` explicit field selection, `note.created` omitting `diff`, and per-event defaults
   - `execute_hook` dispatching `plugin.mosaico.send-action` with `HookEvent` context and stamping `HOOK_LOOPBACK_SESSION_ID`
   - `execute_hook` dispatching a UI command via a mock `MacUiCommandBridge` (`activate: false`), handling `unavailable: true`, and returning `unavailable` when no bridge is attached
   - `plugins/mosaico` rendering `<spiti-context>` for both `Editor` and `HookEvent` contexts
2. **iOS / Mac Catalyst guardrails & tests**:
   - Rebuild `NotesPeer.xcframework` via `apps/ios/scripts/build-notes-peer.sh`
   - `python3 apps/ios/scripts/check-ios-guardrails.py`
   - `tools/xcode-verify` running `SpitiTests/MacHooksSettingsTests` on Mac Catalyst
