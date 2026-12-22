# Implementation Plan: Mosaico Actions & Dual-Mode Hook Triggers (`061-mosaico-actions`)

## Constitution & Architecture Alignment

- **Household Control & Privacy:** Automated hooks enforce existing `enabled`, `where`, `ignore_agent_edits`, and `debounce_secs` guards; selection text is treated as untrusted input and fenced inside rendered prompts; hook logs never dump private note bodies.
- **Clear Ownership & Zero Dual Paths:**
  - `notes-peer` owns synced per-group `PluginGroupConfig.settings_json` (`.settings.json`) and passes `group_settings_json: Option<String>` on `PluginNoteActionContext` inside `LocalNotes::invoke_plugin_note_action`.
  - `plugins/mosaico/rust/src/actions.rs` is the sole owner of Mosaico action parsing, Mustache conditional rendering, `{ask:...}` slot extraction, and NIP-29 dispatch via `MosaicoNip29Client`.
  - `spiti-host` owns `HookAction::Shell | HookAction::Plugin` sum type, forwards opaque per-plugin local config JSON keyed by `plugin_id` via `update_local_config`, and delegates `HookAction::Plugin` through `LocalNotes::invoke_plugin_note_action` with zero Mosaico hardcoding.
  - `MacHooksSettingsView` populates `Plugin Action` pickers dynamically from `note_action_descriptors()` with zero hardcoded plugin/action IDs.

## Module & Type Design

### 1. `crates/spiti-plugin-api/src/lib.rs` & `crates/notes-peer`
- Add `pub group_settings_json: Option<String>` to `PluginNoteActionContext` and `PluginQueryContext` (or pass via `PluginGroupConfig.settings_json`).
- Extend `PluginGroupConfig` in `crates/notes-peer/src/plugins/config.rs` with `#[serde(default)] pub settings_json: BTreeMap<String, serde_json::Value>` and expose UniFFI getters/setters on `LocalNotes` + `PluginHostContext` (`pluginGroupSettingsJSON(for:)` / `setPluginGroupSettingsJSON(_:for:)`).

### 2. `plugins/mosaico/rust/src/actions.rs` & `lib.rs`
- Data model: `MosaicoAction { id: String, title: String, prompt: String }` stored in `MosaicoGroupSettings { actions: Vec<MosaicoAction> }`.
- Template engine (`actions.rs`):
  - `extract_ask_prompts(template: &str) -> Vec<AskPromptSpec>` (`index`, `question`).
  - `render_action_prompt(template: &str, ctx: &RenderContext) -> Result<String, ActionRenderError>`:
    - Handles `{{#selection}}...{{/selection}}` and `{{^selection}}...{{/selection}}`.
    - Substitutes `{path}`, `{group}`, `{selection}` (cleanly delimited), `{selection_offset}`, `{ask:...}`.
    - Returns structured error if any `{ask:...}` input is missing or blank.
- `MosaicoPlugin::query_plugin` handles `"inspect_action"` and `"preview_action"` so Swift never duplicates template parsing.
- `MosaicoPlugin::note_action_descriptors()` registers `"send-action"` (`CommandScope::Path`, `CommandExecutionMode::Headless`, typed `input_schema`).
- `MosaicoPlugin::invoke_note_action` renders the action prompt from `ctx.group_settings_json` and dispatches via `MosaicoNip29Client`.

### 3. `plugins/mosaico/ios/Sources/SpitiMosaicoPlugin/`
- `MosaicoUIPlugin.swift`: register `Mosaico: Send {action} to {agent}` (`id: "send-action"`, `parameterSummary: "Send {action} to {agent}"`, `parameters: [action (.entity), agent (.entity)]`). Implement `completeLauncherArgument`, `displayTitle`, and `dynamicParameters(for:boundArguments:context:)` (querying Rust `inspect_action` to append inline `.text` omnibar slots for any `{ask:...}` prompts — zero separate modal sheet and zero rendered-prompt preview leakage in the omnibar).
- `MosaicoActionsSettingsView.swift` & `MosaicoActionEditorView.swift`: drilled into from **Settings → Mosaico** via `SwiftUI.NavigationLink`, using `SwiftUI.Form` (`.formStyle(.grouped)`), `.swipeActions` / `.onDelete` for action removal, `.sheet` for creating a new action, `.toolbar` + `ToolbarItem(placement: .primaryAction)` for `+ New Action` / `Save`, and `SwiftUI.Menu("Insert Placeholder")` (or `.buttonStyle(.bordered)` `.controlSize(.small)` `SwiftUI.Button`s) for placeholder insertion (keeping any template preview collapsed/optional).

### 4. `crates/spiti-host` & `apps/ios/Spiti/MacHooksSettingsView.swift`
- Replace `HookConfig.command: Vec<String>` with `HookAction`:
  - `HookAction::Shell(Vec<String>)`
  - `HookAction::Plugin(HookPluginAction { plugin_id: String, action_id: String, arguments: BTreeMap<String, String> })`
  - Custom config-boundary `Deserialize`/`Serialize` accepts existing `"command": [...]` or `"plugin_action": {...}` and rejects invalid states (both or neither).
- `spiti-host` forwards opaque per-plugin local config JSON keyed by `plugin_id` via `update_local_config` on startup and executes `HookAction::Plugin` through `LocalNotes::invoke_plugin_note_action`.
- `MacHooksSettingsView.swift`: add native `Picker("Run")` (`.pickerStyle(.segmented)`: `Shell Command` | `Plugin Action`) in `MacHookEditorView`, dynamically listing descriptors from `note_action_descriptors()` via `Picker` (`.pickerStyle(.menu)`) and rendering schema argument fields as native `SwiftUI.TextField`s.

## Native UI Component Commitments

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test |
| --- | --- | --- |
| `MosaicoActionsSettingsView` & `MosaicoActionEditorView` | `SwiftUI.NavigationLink` (Settings drill-in) + `SwiftUI.Form` (`.formStyle(.grouped)`) + `.swipeActions`/`.onDelete` + `.sheet` (create) + `.toolbar` (`ToolbarItem`) + `SwiftUI.TextField` + `SwiftUI.TextEditor` + `SwiftUI.Menu("Insert Placeholder")` / `.buttonStyle(.bordered)` `.controlSize(.small)` `SwiftUI.Button` + `.borderedProminent` `.tint(SpitiPluginTheme.primaryActionTint)` `SwiftUI.Button` + `SwiftUI.ContentUnavailableView` | `MosaicoPluginTests/testMosaicoActionsSettingsAndEditorMountNativeControls` asserts `UICollectionView`/`UITableView`, `UITextField`, `UITextView`, and `UIButton` (including menu-backed insert control) in live `UIHostingController`. |
| `MacHooksSettingsView` (`Plugin Action` mode) | `SwiftUI.Picker` (`.pickerStyle(.segmented)` + `.pickerStyle(.menu)`) + `SwiftUI.TextField` inside existing `SwiftUI.Form` | `MacHooksSettingsTests/testHookEditorPluginActionPickerMountsNativeControls` asserts `UISegmentedControl`, menu-backed `UIButton` (`showsMenuAsPrimaryAction == true || menu != nil`), and `UITextField` inside live `UIHostingController`. |
