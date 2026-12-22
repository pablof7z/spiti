# Feature Specification: Mosaico Actions & Dual-Mode Hook Triggers (`061-mosaico-actions`)

## User Goal

Let household members configure reusable Mosaico prompt actions (with dynamic note context, optional conditional selection blocks, and interactive `{ask:...}` input prompts), invoke them interactively from the Composable Omnibar (`Mosaico: Send {action} to {agent}`), and trigger the exact same actions automatically from Spiti hooks (e.g. dropping a note into `/things-to-research` dispatches `Expand` to `pi-dev`).

## Scope & Ownership

- **Depends on:** `060-composable-omnibar-commands` for inline omnibar pills, completion, and partial application.
- **Owns:** Synced per-group plugin settings in `notes-peer` (`PluginGroupConfig.settings_json`), Rust action template engine & NIP-29 `send-action` execution in `plugins/mosaico/rust`, Mosaico Actions Settings UI + `{ask:...}` modal sheet in `plugins/mosaico/ios`, and generic `HookAction::Plugin` execution in `crates/spiti-host` + `MacHooksSettingsView`.

## User Stories & Acceptance Scenarios

### US1 — Synced Mosaico Actions with Conditional Selection Templates
1. In **Settings → Mosaico → Actions**, user creates/edits an action (e.g. `Expand`, `Reflect`, `Ask`) with `id`, `title`, and `prompt`.
2. Actions persist in the group's synced `PluginGroupConfig.settings_json["mosaico"]` so iPhone, iPad, Mac, and `spiti daemon` share one authoritative list.
3. Prompt templates support `{path}`, `{group}`, `{selection}`, `{selection_offset}`, `{ask:<question>}`, and logic-less Mustache conditional sections `{{#selection}}...{{/selection}}` (and `{{^selection}}...{{/selection}}`).
4. When no text is selected, `{{#selection}}...{{/selection}}` drops the entire block cleanly (including surrounding labels/blockquotes). The Action Editor shows a live side-by-side preview (`With selection` vs `No selection`) rendered by Rust via `query_plugin`.

### US2 — Interactive Omnibar Dispatch & `{ask:...}` Modal
1. User selects `"Hello world"` at offset 15 in `/projects/research/distributed-locks`, opens Omnibar, and completes `Mosaico: Send [Ask] to [pi-dev]`.
2. `MosaicoUIPlugin` inspects the action via Rust `query_plugin`; seeing `{ask:What do you want the agent to do with this?}`, it presents a native SwiftUI sheet (`MosaicoActionAskSheet`) showing the snapshotted path + selection summary, focused text field, and collapsible live rendered prompt preview.
3. Submitting invokes `context.noteData.invokeNoteAction(pluginID: "mosaico", actionID: "send-action", ...)`. Rust renders the prompt (delimiting untrusted selection text) and dispatches via `MosaicoNip29Client`.
4. Actions with no `{ask:...}` slots dispatch immediately without showing a modal.

### US3 — Dual-Mode Automated Hook Triggers
1. In **Settings → Hooks** (or `hooks.json`), user configures a hook rule on `/things-to-research/**` with `Run: Plugin Action`, selecting `Mosaico: Send {action} to {agent}`, `action: expand`, `agent: pi-dev` (plus static inputs if the chosen action has `{ask:...}` slots).
2. `HookConfig` models execution as a single sum type `HookAction::Shell(Vec<String>) | HookAction::Plugin(HookPluginAction)` (rejecting both or neither at serde boundary).
3. When a note is created in `/things-to-research`, `spiti-host` executes `HookAction::Plugin` via `LocalNotes::invoke_plugin_note_action`, reusing `is_enabled`, `ignore_agent_edits`, `debounce_secs`, and `where` guards.
4. Headless hook runs fail fast with a clear diagnostic error if a required `{ask:...}` input is unbound.
