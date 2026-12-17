# Feature Specification: Compiled Plugin Architecture (`054-plugin-architecture`)

**Feature Branch**: `054-plugin-architecture`
**Created**: 2026-12-17
**Status**: Draft (Planning)
**Source**: `projects/spiti/ideas/plugins/{architecture,prfaq,mosaico-plugin}` (Spiti+ Personal group)

## Summary

Introduce a compiled (`xcaddy`/`Kconfig`-style) native plugin platform for Spiti+ built on a unified `LogicalPath` union namespace where `LoroProvider` is simply the default root `PathProvider`. Plugins are native modules (Rust crates + optional Swift packages / Kotlin modules) selected at build time via a single manifest (`plugins.yaml`), compiled into the signed Spiti+ binary, and toggled on/off per group (`Personal` vs. `Household`) via existing synced `.settings.json` settings.

Spiti+ core owns ONLY the generic plugin host contracts across four axes:
1. **Paths & Native Renderers** (`PathProvider` + `resource_kind` renderer dispatch)
2. **Note Enrichment** (non-destructive inline mention/entity chips + fenced block renderers)
3. **Workspace Chrome & Vocabulary** (`@`-mention entities, `⌘P` launcher commands, native `.inspector` panels, per-group plugin settings)
4. **Background Hooks** (in-app and `spiti daemon` CRDT event subscribers)

Plugin-specific domain logic (e.g., Mosaico orchestration, DigDig session indexing, TTS29 synthesis) lives strictly outside Spiti+ core in optional plugin modules.

## User Scenarios & Testing

### User Story 1 — Per-Group Plugin Enablement & Household Isolation (Priority: P1)
As a Spiti+ user with both a `Personal` group and a family `Household` group, I want to enable compiled plugins (such as `mosaico`) only in `Personal` so that my family never sees agent badges, virtual paths, mentions, or commands in `Household`.

**Acceptance Scenarios**:
1. Given a build compiled with `mosaico` enabled in `plugins.yaml`, when I open **Settings → Group → Plugins**, I see compiled plugins toggled **off by default** for every group.
2. When I enable `mosaico` in `Personal`, its mounted paths, `@`-mentions, `⌘P` commands, and inspector tabs appear in `Personal` immediately, while `Household` shows zero plugin UI or paths.
3. When I disable `mosaico` in `Personal`, all of its virtual paths, mentions, commands, and hooks stop immediately without affecting any Loro Markdown notes.

### User Story 2 — Unified `LogicalPath` Virtual Mounts & Graceful Cross-Device Degradation (Priority: P1)
As a user, I want plugins to mount virtual trees (such as live channels, active sessions, or audio artifacts) at ordinary Spiti+ paths alongside my Loro notes, using the exact same sidebar, split panes, tabs, back/forward history, and `⌘P` navigation — without syncing plugin data over Loro or breaking links on devices that lack the plugin.

**Acceptance Scenarios**:
1. Given a group setting binding `/projects/spiti/mosaico` to plugin `mosaico` with options, expanding `/projects/spiti` in the sidebar lazily lists `mosaico` (with a subtle virtual indicator) alongside real Loro folders (`work`, `ideas`) without blocking the main thread or writing anything to Loro or disk `.md` mirrors.
2. Selecting a mounted virtual path opens its compiled native renderer in the current pane, split pane, tab, or detached window using the same `WorkspaceNavigator` pipeline as Loro notes.
3. If a real Loro note and a virtual path share the exact same `LogicalPath`, the real Loro note wins deterministically.
4. On a device in the same group where that plugin is **not** compiled in (e.g., iPhone without Mac-only `mosaico`), opening a link to `/projects/spiti/mosaico/#household/android` renders a clear native unavailable state (*"Requires `mosaico` plugin — unavailable on this device"*) instead of a broken note or offering to create a colliding Loro note.

### User Story 3 — `@`-Mentions, `⌘P` Commands, Inspector Panels & Fenced Blocks (Priority: P2)
As a user, I want enabled plugins to register ephemeral and permanent `@`-mention entities (without modifying `.household.json`), contribute `⌘P` commands, add native `.inspector` tabs alongside the built-in `Info` inspector, and render interactive fenced blocks (e.g., ```` ```mosaico ````) without mutating underlying Markdown.

**Acceptance Scenarios**:
1. Typing `@` in a note shows both human household members and enabled plugin entities (grouped cleanly into active/ephemeral vs. permanent), inserts a structured reference (`[@handle](spiti-entity:<plugin>:<id>)`), and never writes plugin entities to `.household.json`.
2. Opening `⌘P` (`LauncherView`) surfaces commands contributed by enabled plugins in the exact same ranked list and Commands tab as core commands.
3. Opening the note `.inspector` (`⌥⌘I` / toolbar button) shows a native segmented picker switching between `Info` (existing `NotePropertiesInspectorView` with `PathMetadataStore`) and any enabled plugin inspector panel scoped to that note.
4. A fenced code block whose language matches a registered plugin block renderer renders that plugin's native view; when the plugin is disabled or absent, it falls back cleanly to a standard Markdown code block.

### User Story 4 — Live Subitem Presence & Background CRDT Hooks (Priority: P2)
As a user, I want plugins to publish live agent presence on notes and linked checklist subitems using Spiti+'s existing delegated presence mechanism, and react to note changes via `spiti daemon` without hand-maintained shell scripts.

**Acceptance Scenarios**:
1. When a plugin publishes external presence (`Presentity::External` + `PresenceActivity::Working { status }`) on a linked subitem note, the parent checklist row displays the active presence pill from the existing presence/metadata store.
2. When a note changes in an enabled group, compiled plugin hook subscribers receive the debounced `RoomDelta` event with the same loop-prevention guards (`ignore_local`, `ignore_agent_edits`) as `HookConfig`.

## Functional Requirements

- **FR-001 (Build-Time Selection)**: A single repo-root manifest (`plugins.yaml`) selects which compiled plugins are included in a build across Rust (`crates/notes-peer`, `apps/backend`), iOS/Mac (`apps/ios/project.yml`), and Android (`apps/android/settings.gradle.kts`). No runtime `.dylib` loading or interpreter is required in v1.
- **FR-002 (Unified Namespace Router)**: `crates/notes-peer` MUST own a `NamespaceRouter` that resolves every `LogicalPath` against `LoroProvider` (default root) and compiled `PathProvider`s bound via synced `.settings.json` mounts.
- **FR-003 (Hard Loro Isolation)**: Only `LoroProvider` may write to Loro CRDT rooms, `markdown.rs` disk mirrors, or `FolderWatcher`. Plugin data MUST remain strictly local to devices running that plugin; only group enablement and mount bindings sync via `.settings.json`.
- **FR-004 (Unified Selection & Pane Dispatch)**: `apps/ios/Spiti` MUST unify note and plugin-resource addressing on `LogicalPath` (removing duplicate closed `switch` dispatch across iPad/Mac/iPhone) so `WorkspaceNavigator`, layout persistence, tabs, split panes, and `LauncherModel` never branch on Loro vs. plugin.
- **FR-005 (Bounded Lazy Tree Cost)**: `PathProvider::list_children` MUST be lazy (called on folder expand or direct navigation), cursor-paginated, and async — never called synchronously during full `WorkspaceSidebarTree.build` on the main thread.
- **FR-006 (Reuse Existing Primitives)**: Plugins MUST reuse existing `SettingsCatalog` (`.settings.json`) for synced enablement/mounts, existing `Presence::publish_external` (`Presentity::External`) for live presence, existing `PathMetadataStore` (`.plugin(id)`) for read-only metadata, and existing `.inspector(isPresented:)` for inspector panels.
- **FR-007 (Permission & Household Control)**: Every plugin MUST be disabled by default per group, pausable/disableable immediately in Settings, and declare its read/write capabilities. Write-back actions (`PathProvider::invoke`) MUST be explicitly initiated by the user or an enabled hook rule.

## Non-Goals (Explicit YAGNI Boundaries)

- No runtime JavaScript (`JavaScriptCore`/QuickJS) or WASM (`wasmi`) interpreter in this feature (a future runtime host would be a single compiled `SpitiPlugin` implementing these same contracts).
- No plugin marketplace, remote package downloader, or hosted web build service.
- No peer-to-peer streaming of plugin data over Iroh.
- No Mosaico/DigDig/TTS29 domain logic inside Spiti+ core (`crates/notes-peer` or `apps/ios/Spiti`).

## Constitution Alignment

- **I. Household Control**: Plugins are opt-in per group (off by default), explicitly enabled in Settings, and immediately disableable; write-back actions require user action or explicit hook rules.
- **II. Privacy by Default**: Plugin data stays strictly local (never synced into household Loro rooms); only mount configuration syncs; credentials stay out of synced `.settings.json`.
- **III. Clear App Ownership**: Spiti+ owns only the generic host contracts and `LoroProvider`; external systems own their own plugin crates/packages. Markdown files remain 100% readable/editable without any plugin installed.
- **IV. Reliable & Reversible Changes**: Disabling a plugin leaves zero corrupted Markdown or `.household.json` state; Loro notes always win on exact path collision.
- **V. Verification on Real Workflows**: Verified end-to-end using a synthetic in-repo test plugin (`spiti-plugin-echo` / test fixture) across Rust unit/integration tests, SwiftUI runtime UIKit hierarchy tests, and disposable workspaces.
