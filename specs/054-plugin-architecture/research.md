# Phase 0 Research: Compiled Plugin Architecture (`054-plugin-architecture`)

## 1. Two-Shape Architectural Comparison (`/architect`)

### Shape A (Rejected): Additive Parallel Plugin Paths
- Keep `WorkspaceSidebarSelection.note(path: String)` (storage path) and add `.pluginResource(logicalPath: String, providerId: String, resourceKind: String)`.
- Keep separate `PluginSettingsStore` (`plugins.json`), separate `PluginPresenceStore`, keep `WorkspaceDestination.file(path:)`, and keep the 3 duplicated `switch` dispatch blocks in `WorkspaceSplitView` / `WorkspaceViews`.
- **Why rejected**:
  - Forces every navigation/UI consumer (`WorkspaceNavigator`, `WorkspaceSidebarTree`, `WorkspaceLayoutController`, `LauncherModel`, `WorkspaceSplitView`, `DetachedWindowTarget`) to branch on Loro vs. plugin.
  - Duplicates `SettingsCatalog` (`.settings.json`) and `Presence::publish_external` (`Presentity::External`).
  - Persisting `providerId`/`resourceKind` inside saved split layouts goes stale whenever group mount bindings change.

### Shape B (Selected): First-Principles Unified `LogicalPath` Namespace + Leaf API Crates + Primitive Reuse
- **Leaf API boundaries (zero circular dependencies)**:
  - Rust: `crates/spiti-plugin-api/` (leaf crate owning `PathProvider`, `SpitiRustPlugin`, `PluginHookSubscriber`, `PluginError`, and value types). Both `crates/notes-peer` and optional `plugins/<id>/rust` crates depend on `crates/spiti-plugin-api`.
  - iOS/Mac: `apps/ios/SpitiPluginKit/` (local SwiftPM library package depending only on `SwiftUI` + `NotesPeer`, owning `SpitiUIPlugin`, `PluginHostContext`, `PluginInspectorTab`, `MentionEntity`, `PluginLauncherCommand`). Both `Spiti` app target and optional `plugins/<id>/ios` packages depend on `SpitiPluginKit`.
  - Android: `:core-domain` (`io.f7z.spiti.plugin`) already serves as the leaf Kotlin library depended on by both `:app` and optional `:plugin-<id>` modules.
- **`NamespaceRouter` in `crates/notes-peer`** is the single path-resolution AND mount-discovery boundary:
  - Checks `PathResolver::resolve_existing(&logical_path)` directly for Loro precedence (no unused `LoroProvider: PathProvider` wrapper).
  - Evaluates synced `.settings.json` mounts (`crates/notes-peer/src/plugins/config.rs` is the sole parser/writer/validator; typed UniFFI accessors expose `plugin_group_config`, `set_plugin_enabled`, `upsert_plugin_mount`, `remove_plugin_mount`, and `workspace_mount_points` so Swift/Kotlin never parse plugin JSON or match globs).
  - Delegates virtual paths to compiled `PathProvider`s with timeout-aware `poll_delta` strictly outside `LocalNotes.store` mutex.
- **Complete Selection & Pane Dispatch Unification (`apps/ios/Spiti`)**:
  - Replace `WorkspaceSidebarSelection.note(path:)` with `.path(String)` (and collapse `.home` to `static let home = Self.path("/")`), update `WorkspaceDestination.file(...)` → `.path(logicalPath:...)`, drop dual `notePath` from `WorkspaceSidebarNode`, and update `WorkspaceLayoutController` (`reconcileDeletedNotes` / `sanitizeAgainstStore`) to consult `NamespaceRouter` so open virtual panes are never wiped to `.home`.
  - Collapse the 3 duplicated selection `switch` blocks (`detailRootContent`, `macSplitLeafRootContent`, `compactRootDestination`) into one `WorkspaceContentView` routing `ResolvedPath::Loro` directly to existing `WorkspaceDocumentScreen` (zero note-vs-view fork!).
- **Existing primitives reused without duplication**:
  - Presence → `LocalNotes::publish_external_presence` (`Presentity::External`) → `WorkspaceStore.activePresenceByPath` passed as optional badge into pure `ChecklistItemRow` by its callers (`SegmentedChecklistSection`, `TodosView`, `SegmentedInlineViewSection`).
  - Read-only Inspector metadata → `PathMetadataStore` (already defines `PathMetadataSource.plugin(String)`).
  - Inspector panels → decouple `PropertiesInspectorState` from Loro-only `activeTarget` via `InspectorSubject` so `.inspector(isPresented:)` works on both Loro and virtual paths with a native segmented `Picker`.
  - Mentions → extend canonical `WorkspaceMentions` (`WorkspaceMentionSpan`) to own both `household-member:<uuid>` and `spiti-entity:<plugin-id>:<entity-id>` under one `MentionProvider` protocol; extend `SegmentedAutocompletePopover`'s existing UIKit `UITableView` to grouped sections.
  - `⌘P` Launcher → `LauncherCommandProvider` protocol feeding `LauncherView` (`ScrollView` + `LazyVStack`).
  - Fenced blocks → extend `SegmentedDocumentCodec` (`single-codec-boundary`) with `.pluginBlock(language:source:)` extracted only for currently enabled plugin fence languages.
  - Daemon hooks → wire `PluginHookSubscriber` into `apps/backend/src/hooks.rs::spawn_group_hook_watcher` AND update `apps/backend/src/daemon.rs:301` so the watcher starts whenever `!self.hooks.is_empty() || !plugin_subscribers.is_empty()`.

## 2. Key Technical Decisions

### Decision 1: Build-Time Manifest (`plugins.yaml`) + Deterministic Codegen
- **Decision**: Single repo-root `plugins.yaml` consumed by `tools/sync-plugins.py` (with `--check` enforced in CI guardrails) generating thin registration glue for Rust, XcodeGen (`apps/ios/project.yml` + `GeneratedPluginRegistry.swift`), and Android (`settings.gradle.kts` + `GeneratedPluginRegistry.kt`).
- **Rationale**: Zero runtime `.dylib` loading (100% App Store / TestFlight compliant), zero bridge overhead, full native SwiftUI/UIKit/Compose capability.

### Decision 2: Synced Bindings in `.settings.json` (Rust-Owned), Local-Only Plugin Data
- **Decision**: `crates/notes-peer/src/plugins/config.rs` owns reading, validating, and writing `plugins.enabled` and `plugins.mounts` inside existing `.settings.json` (`SettingsCatalog`). Plugin data never syncs peer-to-peer.
- **Rationale**: Reuses existing Loro `settings` sync; devices without a plugin compiled in automatically resolve synced virtual paths to `UnavailablePlugin { reason: NotCompiled }` with zero Swift/Kotlin JSON parsing duplication.

### Decision 3: Timeout-Aware `poll_delta` Outside `LocalNotes.store` Lock
- **Decision**: `PathProvider::poll_delta(ctx, rel_path, since_cursor, timeout)` returns `Result<Option<ProviderDelta>, PluginError>` and is invoked strictly without holding `LocalNotes.store` mutex.
- **Rationale**: Prevents slow external plugin I/O from stalling Loro reads/writes or leaking blocking background threads across UniFFI.
