# Wire, Deep-Link, Pin, & RPC Contracts (`066-omnibar-uniform-primitives`)

## 1. Canonical Placement Tokens (Generated from `schema/placement_vocabulary.json`)

Defined once in `schema/placement_vocabulary.json` and generated via `tools/gen_placement_vocabulary.py` into Swift (`SpitiPluginKit`), Rust (`crates/notes-peer`, imported by `spiti_cli.rs` & `open.rs`), and Kotlin (`core-domain`), with `--check` enforced in iOS and Android guardrails:

- **Parameter IDs:** `"disposition"`, `"split-size"`
- **Disposition values (kebab-case only; zero aliases):**
  `"current"`, `"new-tab"`, `"background-tab"`, `"split-right"`, `"split-left"`, `"split-down"`, `"split-up"`, `"new-window"`, `"external"`
- **Split size values:** Defined once in transport-independent `schema/placement_vocabulary.json` and generated via `tools/gen_placement_vocabulary.py` into `SpitiPluginKit` (`PlacementVocabulary.generated.swift`), `crates/notes-peer` (`placement_vocabulary.generated.rs`), and Android `core-domain` (`PlacementVocabulary.generated.kt`): `<pct>%` (`0 < pct < 100`), `<px>px` (`px > 0`), or fraction `0 < n < 1`, plus canonical `presets` and `wireValue`. Every producer and consumer (`ParameterTypeRegistry`, `OpenURIArguments`, `workspace_url.rs`, `spiti_cli.rs`, `open.rs`, Android `PathPinnedCommands.kt`) consumes this generated `SplitPaneSize` directly without coupling `SpitiPluginKit` to `NotesPeer` or letting the URL codec own placement validation.

## 2. `.settings.json` `pinned_commands` & Persisted Kanban Views (iOS + Android)

Top-level `"path"` and `"disposition"` keys, `PinnedOpenDisposition`, `KanbanNoteOpenTarget`, and Android's opaque unparseable-record preservation (`PathPinnedCommands.kt:95-99`) and raw-string Kanban `openTarget` passthrough (`ViewDocument.kt:538,570-571`) are deleted on both platforms (clean cutover with zero runtime legacy decoders). Any existing workspace `.settings.json` pins **and** persisted Kanban Views (`openTarget` tokens `current_pane` → `current`, `split_right` → `split-right`, `split_below` → `split-down`, `foreground_tab` → `new-tab`, `background_tab` → `background-tab`, `new_window` → `new-window`) are migrated once via a one-off offline conversion script before rollout. The allowed Kanban open-target subset is defined in a separate Kanban-owned `schema/kanban_open_targets.json` (generated into `apps/ios/Spiti/KanbanOpenTargets.generated.swift` and `apps/android/core-domain/.../views/KanbanOpenTargets.generated.kt`, keeping generic `schema/placement_vocabulary.json`, `SpitiPluginKit`, and `crates/notes-peer` free of Kanban policy) and consumed by the Kanban owner on both iOS (`KanbanBoardConfig.openTargetCapabilities`) and Android (`ViewDocument.kt`)—so both platforms read, validate, and write the exact same typed Kanban placement subset without preserving unparseable legacy blobs. Every pin uses one uniform shape:

```json
{
  "id": "uuid",
  "title": "Report Bug",
  "icon": "ant",
  "command_id": "workspace.new-note",
  "arguments": {
    "directory": "/projects/bugs",
    "template": "/templates/bug",
    "disposition": "split-down",
    "split-size": "240px"
  }
}
```

Path pins use the exact same shape with `"command_id": "workspace.open-uri"` and `"arguments": { "uri": "/projects/spiti/architecture", "disposition": "new-tab" }`.

## 3. Mac App Command Server RPC (`MacAppCommandServer.swift` ↔ `apps/backend/src/bin/spiti_commands/open.rs`)

- **Deleted RPC methods & payloads:** `navigate`, `open-folder`, `open-uri`, `RawNavigateParams`, `RawOpenFolderParams`, `RawOpenURIParams`, `RawRunParams.disposition`, `MacAppRunCommand.disposition`, `MacAppNavigateCommand`, `MacAppOpenFolderCommand`, `MacAppOpenURICommand`.
- **Single execution RPC (upgrading `MacUiRunParams` in `crates/spiti-host/src/mac_ipc.rs`, `apps/backend/src/bin/spiti_commands/run.rs`, and `MacAppCommandServer.swift` — zero second envelope, and retiring raw `workspace_group_id` UUID in favor of opaque `workspace_address`):**
  For `spiti open` on a workspace note, `arguments["uri"]` is the **sole** destination (carrying the codec-produced canonical `spiti://` deep link from `notes_peer::workspace_url`, omitting `workspace_address`):
  ```json
  {
    "command": "run",
    "params": {
      "id": "workspace.open-uri",
      "activate": true,
      "arguments": {
        "uri": "spiti://<opaque-workspace-host>/projects/spiti/architecture",
        "disposition": "split-right",
        "split-size": "33%"
      }
    }
  }
  ```
  For destination-free `spiti run` commands targeting a specific workspace, `MacUiRunParams` carries the same codec-produced opaque `workspace_address` (resolved at `GroupRegistry`, replacing raw `workspace_group_id` UUID so there is only one workspace address representation on the wire). Local directory opens send the exact same `MacUiRunParams` shape with `"id": "workspace.open-folder"` and `"arguments": { "folder": "/abs/path", "path": "<optional>", "createIfMissing": true, "disposition": "split-right", "split-size": "33%" }`. Both `spiti run` and `spiti open` share `MacUiRunParams` verbatim.
- **CLI (`spiti open`):** `OpenArgs` in `apps/backend/src/bin/spiti_cli.rs` adds `--split-size <SIZE>`, wired into both `"run"` RPC `arguments["split-size"]` and `--print-url`.

## 4. Deep-Link URL Contracts (Single Shared `notes-peer` Codec via UniFFI)

All URL builders and parsers on iOS (`SpitiDeepLink.swift`, `GroupRegistry.swift`, `LauncherModel.swift`), Android (`core-peer/SpitiDeepLinkNativeCodec.kt` implementing `core-domain`'s pure interface), and Rust CLI (`apps/backend/src/bin/spiti.rs` `spiti read` `:1274-1311`, `spiti_cli.rs`, `open.rs`) delegate to one shared URL codec in `crates/notes-peer/src/workspace_url.rs` (zero secondary URL splitters). Synced-group note links derive their opaque workspace host strictly from the globally unique immutable group UUID (`"local"` reserved for the single default unnamed local workspace), while separately addressable local-folder workspaces use canonical `spiti://folder?path=<canonical-folder-path>&file=<logical-path>`—keeping registry-scoped local storage IDs strictly internal to their owner so renames, duplicate names, cross-registry collisions, and differing rosters never misroute (missing targets return an exact `.unavailable`/`.failed` result; verified by unit tests including `spiti open --print-url` → `spiti read` succeeding after a group rename, unknown address failing, two distinct local-folder workspaces with identical logical paths, and cross-registry unavailable routes).

- **Note deep link (only canonical form; `spiti://note?` deleted everywhere):**
  `spiti://<opaque-workspace-host>/<logical-path>[?item=<id>][&disposition=<kebab>][&split-size=<wireValue>]`
  Unnamed/local workspaces use `<opaque-workspace-host> = "local"`.
- **Folder deep link:**
  `spiti://folder?path=<abs-path>[&file=<rel-path>][&create=1][&disposition=<kebab>][&split-size=<wireValue>]`
- **Single ingress parse & typed scene continuation (`OpenURIArguments`):** When `workspace.open-uri` receives a `spiti://` URI carrying `?disposition=` or `&split-size=` alongside invocation `arguments`, `OpenURIArguments` parses the URI **once** at ingress into a typed `(destination: WorkspaceURIAddress, placement: PanePlacement)`—seeding URI-embedded placement bindings and applying explicit invocation `arguments` through the exact same `ParameterTypeRegistry.mutateBinding` / `resolveSchema` primitive used by the Omnibar (so explicit `arguments` win and dependent `split-size` pruning follows one shared rule without a duplicate split-pruning path)—and on Mac Catalyst hands that typed pair directly to the target scene's `WorkspaceCommandDispatcher` via a typed scene-addressed continuation (never re-serializing back into raw `[String: CommandValue]` arguments or re-entering `CommandRouter.dispatch`).

## 5. `SpitiPluginKit` Command & Navigation ABI

- `PluginLauncherCommand.perform` signature: `(PluginCommandInvocation) async throws -> CommandValue?` (no `disposition:` parameter).
- `PluginNavigationHost.openPluginTarget(_:placement:revealIfOpen:)` and `openPath(_:placement:)` accept `placement: PanePlacement? = nil`. Precedence: explicit non-nil `placement` wins; `nil` inherits `@TaskLocal activeCommandPlacement`, falling back to target default.
