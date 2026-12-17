# Contracts: Compiled Plugin Architecture (`054-plugin-architecture`)

## 1. Build-Time Manifest Contract (`plugins.yaml`)

Single repo-root manifest consumed by `tools/sync-plugins.py`:

```yaml
# plugins.yaml — compiled native plugins included in this build
plugins:
  - id: echo-test                 # synthetic test plugin (always available in test builds)
    rust_crate: plugins/echo-test/rust
    swift_package: plugins/echo-test/ios
    android_module: ":plugin-echo-test"
    platforms: [macos, ios, android, daemon]
    test_only: true
```

- `tools/sync-plugins.py --check` is enforced by `check-ios-guardrails.py` and `check-android-guardrails.py`.
- Dependency DAG (strictly acyclic across all toolchains):
  - **Rust**: `crates/spiti-plugin-api` ← `plugins/<id>/rust` ← `crates/notes-peer` (via optional Cargo/Bazel deps) ← `apps/backend`
  - **iOS/Mac**: `NotesPeer` → `apps/ios/SpitiPluginKit` ← `plugins/<id>/ios` ← `Spiti` app target
  - **Android**: `:core-peer` + `:core-domain` ← `:plugin-<id>` ← `:app`

---

## 2. Leaf Rust Plugin API (`crates/spiti-plugin-api/src/lib.rs`)

Zero dependency on `crates/notes-peer`, `LogicalPath`, or `WorkspacePath`. `PathProvider` speaks exclusively in mount-relative paths (`rel_path`) on both inputs and outputs; `NamespaceRouter` in `crates/notes-peer` validates mount containment (rejecting `..` / absolute paths) and joins `(mount_root, node.rel_path)` into canonical `LogicalPath` before returning `FfiVirtualPage` over UniFFI.

### `PathProvider`
```rust
pub trait PathProvider: Send + Sync {
    fn provider_id(&self) -> &'static str;

    fn list_children(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError>;

    fn stat(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
    ) -> Result<VirtualNode, PluginError>;

    fn read(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
    ) -> Result<ArtifactPayload, PluginError>;

    /// Timeout-aware delta poll; executed strictly outside `LocalNotes.store` mutex.
    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        timeout: std::time::Duration,
    ) -> Result<Option<ProviderDelta>, PluginError>;

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError>;
}
```

### `SpitiRustPlugin` & `PluginHookSubscriber`
```rust
pub trait SpitiRustPlugin: Send + Sync {
    fn descriptor(&self) -> PluginDescriptor;
    fn path_provider(&self) -> Option<Arc<dyn PathProvider>> { None }
    fn hook_subscriber(&self) -> Option<Arc<dyn PluginHookSubscriber>> { None }
}

pub trait PluginHookSubscriber: Send + Sync {
    fn subscriber_id(&self) -> &'static str;
    fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError>;
}
```
- Daemon wiring (`apps/backend/src/daemon.rs` + `hooks.rs`): `spawn_group_hook_watcher` spawns whenever `self.hooks_enabled && (!self.hooks.is_empty() || !plugin_subscribers.is_empty())` and dispatches `RoomDelta` events to subscribers whose `plugin_id` is in that group's `plugins.enabled`, reusing existing debounce, `ignore_local`, `ignore_agent_edits`, and `MAX_CONCURRENT_HOOKS`.

### UniFFI Surface Additions (`crates/notes-peer/src/ffi.rs` on `LocalNotes`)
Typed methods (returning `PluginError`, never exposing raw `.settings.json` plugin JSON to clients):
- `compiled_plugins(&self) -> Vec<FfiPluginDescriptor>`
- `plugin_group_config(&self) -> Result<FfiPluginGroupConfig, PluginError>`
- `set_plugin_enabled(&self, plugin_id: String, enabled: bool) -> Result<(), PluginError>`
- `upsert_plugin_mount(&self, mount: FfiMountBinding) -> Result<(), PluginError>`
- `remove_plugin_mount(&self, mount_id: String) -> Result<(), PluginError>`
- `workspace_mount_points(&self) -> Result<Vec<FfiMountPointNode>, PluginError>`
- `resolve_path(&self, logical_path: String) -> Result<FfiResolvedPath, PluginError>`
- `list_virtual_children(&self, logical_path: String, cursor: Option<String>, limit: u32) -> Result<FfiVirtualPage, PluginError>`
- `read_virtual_resource(&self, logical_path: String) -> Result<FfiArtifactPayload, PluginError>`
- `invoke_virtual_action(&self, logical_path: String, action_id: String, payload_json: String) -> Result<FfiProviderActionResult, PluginError>`
- `poll_virtual_delta(&self, logical_path: String, since_cursor: Option<String>, timeout_ms: u32) -> Result<Option<FfiProviderDelta>, PluginError>`

*(Invariant: `list_virtual_children`, `read_virtual_resource`, `invoke_virtual_action`, and `poll_virtual_delta` resolve the mount/provider under a brief read lock, release `LocalNotes.store` mutex, and invoke the `PathProvider` lock-free.)*

---

## 3. Leaf Swift Package (`apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift`)

Shared local SwiftPM library package depended on by both `Spiti` and compiled `plugins/<id>/ios` packages:

```swift
public struct PluginMountPoint: Hashable, Sendable {
    public let mountID: String
    public let logicalPath: String
    public let parentLogicalPath: String
    public let title: String
    public let pluginID: String
    public let available: Bool
}

@MainActor
public protocol PluginHostContext: AnyObject {
    func mountPoints(for pluginID: String) -> [PluginMountPoint]
    func noteProperties(for logicalPath: String) -> [String: String]
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> FfiVirtualPage
    func readVirtualResource(at logicalPath: String) async throws -> FfiArtifactPayload
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> FfiProviderActionResult
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> FfiProviderDelta?
    func openPath(_ logicalPath: String)
}

@MainActor
public protocol SpitiUIPlugin {
    var pluginID: String { get }

    /// Native SwiftUI renderer for a `resource_kind` owned by this plugin.
    func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: PluginHostContext
    ) -> AnyView?

    /// Optional native fenced code block view for a fence language (e.g. "mosaico").
    func makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: PluginHostContext
    ) -> AnyView?

    /// Fence languages owned by this plugin (passed to SegmentedDocumentCodec when enabled).
    var registeredFenceLanguages: Set<String> { get }

    /// Optional native inspector tab rendered inside NavigationSplitView's `.inspector(isPresented:)`.
    func inspectorTab(
        for logicalPath: String,
        context: PluginHostContext
    ) -> PluginInspectorTab?

    /// Dynamic `@`-mention entities (ephemeral + permanent) for enabled groups.
    func mentionEntities(query: String, context: PluginHostContext) -> [MentionEntity]

    /// Commands contributed to the unified `⌘P` launcher (`LauncherView`).
    func launcherCommands(context: PluginHostContext) -> [PluginLauncherCommand]
}
```
*(Note: `AnyView` is strictly confined to `SpitiPluginKit` / `SpitiPluginHost`, NEVER inside `WorkspaceSplitTreeView.swift`, preserving `no-anyview-in-split-tree`.)*

### Single Pane Content Boundary (`apps/ios/Spiti/Plugins/WorkspaceContentView.swift`)
Replaces the 3 closed selection `switch` blocks (`detailRootContent`, `macSplitLeafRootContent`, `compactRootDestination`):
- Resolves `WorkspaceSidebarSelection.path(logicalPath)` via `NamespaceRouter`:
  - `.loro(storagePath, logicalPath)` → routes directly to existing **`WorkspaceDocumentScreen`** (handles prose notes, root/home, and `type: view` notes with zero consumer-side note-vs-view fork).
  - `.plugin(id, kind)` → `pluginHost.makeResourceView(for: kind, logicalPath: logicalPath, context:)`; if `nil`, renders `PluginPlainTextFallbackView` (`SwiftUI.ScrollView` + read-only `SwiftUI.Text` with `.textSelection(.enabled)`).
  - `.unavailablePlugin(id, reason)` → `UnavailablePluginView` (`SwiftUI.ContentUnavailableView` with a native `Button` inside `actions:` to open Group Plugins Settings when `reason == .disabledInGroup`).

---

## 4. Android Parity Contract (`apps/android/core-domain/`)

Mirrors the exact same host boundary in `:core-domain` (`io.f7z.spiti.plugin`):
- `interface SpitiAndroidPlugin` (`pluginId`, `registeredFenceLanguages`, `resourceComposable`, `fencedBlockComposable`, `mentionEntities`, `launcherCommands`).
- Consumes the exact same typed UniFFI `LocalNotes` plugin config, mount point, and virtual path methods generated into `:core-peer` — zero `.settings.json` JSON parsing in Kotlin.
