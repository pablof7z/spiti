# Feature Specification: Hook Palette Command Dispatch & Event Context

**Feature Branch**: `063-hook-palette-commands`
**Created**: 2026-12-23
**Status**: Draft

## User Intent

Allow Spiti+ hooks to invoke any command from the unified command palette / command registry — including composable multi-argument commands like `"mosaico: send [action] to [agent] with [text]"` (`plugin.mosaico.send-action`) — with hook-selected event context (analogous to how manual palette invocations attach editor context like path, cursor position, and selected text).

A hook must be able to decide *what* context to send (for example, on `note.created` sending path and optionally body; on `note.updated` sending path and diff; or binding command arguments dynamically from event fields such as frontmatter or path).

## User Scenarios & Testing

### User Story 1 — Invoke Composable Headless Commands from Hooks with Chosen Event Context (Priority: P1)

A user configures a hook on `note.created` or `note.updated` to run `plugin.mosaico.send-action` with `action = "review"`, `agent = "@architect-pi"` (or `"{event.frontmatter.mosaico-agent}"`), optional prompt text (`ask_0`), and selects which event context fields to include (`path`, `event`, `diff`, `body`, `frontmatter`, `author`, `group`).

**Acceptance Scenarios**:
1. **Given** a hook configured with `app_command` targeting `plugin.mosaico.send-action`, `context: ["path", "event", "diff"]`, and `arguments: { "action": "review", "agent": "@architect-pi" }`, **When** a matching note is updated, **Then** `spiti-host` invokes `plugin.mosaico.send-action` in-process with `CommandInvocationContext::HookEvent` containing `path`, `event: "note.updated"`, and `diff` (omitting `body`, `author`, `frontmatter`), and Mosaico renders `<spiti-context>` with those exact fields.
2. **Given** the same hook firing on `note.created` with `context: ["path", "event", "diff"]`, **When** the new note is created, **Then** `path` and `event: "note.created"` are sent and `diff` is naturally omitted because there is no prior version.
3. **Given** a hook with dynamic argument binding `agent = "{event.frontmatter.mosaico-agent}"` and `ask_0 = "Check {event.path}"`, **When** a note with frontmatter `mosaico-agent: "@dev-pi"` is saved, **Then** single-pass argument binding resolves `agent` to `"@dev-pi"` and `ask_0` to `"Check /notes/foo"`, and literal `{event.*}` strings inside note content or frontmatter values are never double-expanded.
4. **Given** a hook-triggered command that mutates a note (such as `plugin.mosaico.set_agent`), **When** the command writes to Loro, **Then** the write is attributed with `HOOK_LOOPBACK_SESSION_ID` so default hooks ignore the loopback write and do not loop infinitely.

### User Story 2 — Invoke Mac UI Palette Commands from Hooks via In-Process Bridge (Priority: P2)

A user configures a hook targeting a UI-owned command ID (such as `workspace.new-note` or `layout.switch.<id>`).

**Acceptance Scenarios**:
1. **Given** a hook targeting a UI command with `activate: false` (default) running in `Spiti+.app`, **When** the hook fires while a workspace window is open, **Then** `spiti-host` dispatches the command in-process over `MacUiCommandBridge` without spawning `spiti` CLI or stealing app focus.
2. **Given** the same hook firing while no workspace window is open (or on a headless daemon host without a UI bridge), **When** the hook executes, **Then** it fails fast with `status: "unavailable"` and a clear diagnostic error without opening a window or crashing.

### User Story 3 — Compose Command Hooks in Mac Settings Using Native Controls (Priority: P2)

A user opens Settings → Hooks on Mac to create or edit an App Command hook.

**Acceptance Scenarios**:
1. **Given** the Hook Editor sheet on Mac, **When** the user selects `App Command` in the action picker, **Then** they can pick a command from the unified command registry via a native searchable command picker showing each command's title, ID, and execution mode (`Headless` vs `UI`).
2. **Given** a composable plugin command (such as `plugin.mosaico.send-action`), **When** selected in the Hook Editor, **Then** the editor displays native parameter controls using live completions (`completeLauncherArgument`) and dynamic trailing parameters (`dynamicParameters`, such as `ask_0`), allows typing `{event.*}` bindings, and provides native toggles to choose which event context fields (`Path`, `Event`, `Space`, `Author`, `Frontmatter`, `Diff`, `Body`) to send.

## Requirements

- **FR-001**: Replace `HookAction::PluginAction` with a single unified `HookAction::AppCommand(HookAppCommand)` carrying `command_id`, `arguments`, `context`, and `activate` (no dual-path shim).
- **FR-002**: Define a shared `CommandInvocationContext` (`Editor` | `HookEvent`) in `spiti-plugin-api` and thread it through `PluginNoteActionContext` and `LocalNotes::invoke_plugin_note_action_with_context`.
- **FR-003**: Implement single-pass, injection-safe event placeholder substitution for `HookAppCommand.arguments` (`{event.path}`, `{event.event}`, `{event.group}`, `{event.author}`, `{event.diff}`, `{event.body}`, `{event.frontmatter.<key>}`).
- **FR-004**: Compute `body` and `diff` lazily only when `HookConfig::needs_body()` or `HookConfig::needs_diff()` is true (respecting Privacy by Default).
- **FR-005**: Render `CommandInvocationContext::HookEvent` cleanly in `plugins/mosaico/rust/src/actions.rs` (`format_spiti_context_envelope`) alongside existing `Editor` context.
- **FR-006**: Dispatch `plugin.<plugin_id>.<action_id>` commands in-process via `LocalNotes` (using `parse_canonical_plugin_command_id` in `spiti-plugin-api`), and dispatch non-plugin UI commands in-process via `MacUiCommandBridge` (defaulting to `activate: false`, returning `unavailable` when no UI host is attached).
- **FR-007**: Stamp hook-triggered plugin mutations with `HOOK_LOOPBACK_SESSION_ID` to prevent recursive hook loops.
- **FR-008**: Update `MacHooksSettingsClient` and `MacHooksSettingsView` to use `app_command` with native SwiftUI command selection, composable parameter completion, and event context toggles, backed by runtime UIKit hierarchy tests.

## Constitutional Alignment

- **Household Control**: Hooks explicitly opt into `activate` (default `false`) and never steal focus or fire unconfigured actions; global Pause/Resume still gates all rules.
- **Privacy by Default**: Only the explicitly selected `HookContextField` values are computed and attached; diagnostic logs (`hooks.log.jsonl`) never log bodies, diffs, or private record contents.
- **Clear App Ownership**: `spiti-plugin-api` owns `CommandInvocationContext` and canonical plugin command ID parsing; `spiti-host` owns hook matching, argument binding, context assembly, and dispatch; plugins own command rendering/execution; `apps/ios` owns native Settings UI and `MacUiCommandBridge`.
- **Reliable & Reversible Changes**: Loopback attribution prevents runaway cycles; UI commands fail fast when unavailable instead of queueing stale mutations.
