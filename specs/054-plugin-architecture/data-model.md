# Data Model: Compiled Plugin Architecture (`054-plugin-architecture`)

## 1. Synced Group & Mount Configuration (Sole Owner: `crates/notes-peer/src/plugins/config.rs`)

Stored as optional JSON keys inside Spiti+'s existing Loro-synced `.settings.json` (`crates/notes-peer/src/workspace.rs::SETTINGS_ROOM`). Clients NEVER parse or write this JSON directly; they call typed UniFFI methods on `LocalNotes`.

### Root `.settings.json` (scope `""`)
```json
{
  "plugins": {
    "enabled": ["mosaico"],
    "mounts": [
      {
        "id": "project-mosaico",
        "pattern": "/projects/*/mosaico",
        "plugin": "mosaico",
        "options": { "workspace_from_parent": true }
      }
    ]
  }
}
```

### Directory `.settings.json` (e.g. `projects/spiti/.settings.json`)
```json
{
  "plugins": {
    "mounts": [
      {
        "id": "spiti-mosaico",
        "mount_path": "/projects/spiti/mosaico",
        "plugin": "mosaico",
        "options": { "channel": "#household" }
      }
    ]
  }
}
```

### Validation Rules (enforced exclusively in `config.rs`)
- `plugins.enabled`: kebab-case `plugin_id` strings (`^[a-z0-9][a-z0-9-]{0,31}$`). Default: `[]` (all plugins disabled per group).
- `plugins.mounts[]`:
  - Exactly one of `mount_path` (canonical `LogicalPath`) or `pattern` (glob matching canonical `LogicalPath` segments).
  - `plugin`: non-empty `plugin_id`.
  - `options`: JSON object containing **non-secret configuration only** (credentials stay in Keychain / OS environment).
- **Precedence**:
  1. Exact Loro note at `LogicalPath` (checked via `PathResolver::resolve_existing`) ALWAYS wins over any virtual mount.
  2. Among mounts: exact `mount_path` > `pattern`; longer prefix > shorter prefix; deterministic tie-break by `id`.

---

## 2. Leaf Rust Provider Entities (`crates/spiti-plugin-api/src/lib.rs`)

Strictly provider-facing types with **zero dependency on `crates/notes-peer`**, zero `WorkspacePath`, zero `LogicalPath`, and zero host routing/config types. `PathProvider` speaks exclusively in mount-relative paths on both inputs and outputs.

| Entity | Fields | Owner / Invariants |
| --- | --- | --- |
| `PluginDescriptor` | `id: &'static str`, `display_name: &'static str`, `capabilities: PluginCapabilities`, `platforms: PlatformMask` | Immutable static metadata compiled into `PluginRegistry`. |
| `PluginCapabilities` | `provides_paths: bool`, `supports_write_back: bool`, `provides_hooks: bool` | Enforced at host boundary (`invoke` returns `PluginError::CapabilityDenied` if `!supports_write_back`). |
| `PluginError` | `NotFound(String)` \| `CapabilityDenied(String)` \| `InvalidConfig(String)` \| `InvalidAction(String)` \| `ProviderFailure(String)` | Typed error enum exported over UniFFI (distinct from fieldless note-only `WorkspaceError`). |
| `VirtualNode` | `rel_path: String`, `title: String`, `resource_kind: String`, `is_container: bool`, `icon: Option<String>`, `badge_text: Option<String>`, `status_tone: Option<StatusTone>` | Mount-relative node returned by lazy paginated `PathProvider::list_children` / `stat`; `NamespaceRouter` validates containment (rejects `..` / absolute paths) and joins with the mount prefix to form canonical `LogicalPath`. |
| `VirtualPage` | `nodes: Vec<VirtualNode>`, `next_cursor: Option<String>` | Bounded page size (default 50, max 200). |
| `ArtifactPayload` | `resource_kind: String`, `content_type: String`, `bytes: Vec<u8>`, `cursor: Option<String>`, `capabilities: NodeCapabilities` | Point-in-time snapshot returned by `PathProvider::read`. |
| `ProviderDelta` | `cursor: String`, `kind: DeltaKind` (`Upsert` \| `Remove` \| `Refresh`), `payload: Option<ArtifactPayload>` | Returned by timeout-aware `PathProvider::poll_delta`. |
| `ProviderAction` / `ProviderActionResult` | `action_id: String`, `payload_json: String` → `ok: bool`, `message: Option<String>`, `updated_payload: Option<ArtifactPayload>` | Typed write-back channel (e.g. posting a reply). |

## 2b. Host-Owned Config & Routing Entities (`crates/notes-peer/src/plugins/`)

Owned exclusively inside `crates/notes-peer` (where `LogicalPath` and `WorkspacePath` already live — never leaked into `crates/spiti-plugin-api`).

| Entity | Location | Fields | Owner / Invariants |
| --- | --- | --- | --- |
| `MountBinding`, `MountMatcher`, `PluginGroupConfig` | `crates/notes-peer/src/plugins/config.rs` | `id: String`, `matcher: MountMatcher`, `plugin_id: String`, `options_json: String`, `enabled: Vec<String>` | Parsed, validated, and written exclusively by `config.rs` over `SettingsCatalog`. |
| `MountPointNode` | `crates/notes-peer/src/plugins/router.rs` | `mount_id: String`, `logical_path: LogicalPath`, `parent_logical_path: LogicalPath`, `title: String`, `plugin_id: String`, `available: bool`, `unavailable_reason: Option<UnavailableReason>` | Materialized by `NamespaceRouter::workspace_mount_points` so Swift/Kotlin never match globs. |
| `ResolvedPath` | `crates/notes-peer/src/plugins/router.rs` | `Loro { storage_path: WorkspacePath, logical_path: LogicalPath }` \| `Plugin { plugin_id: String, mount_id: String, rel_path: String, logical_path: LogicalPath, resource_kind: String }` \| `UnavailablePlugin { plugin_id: String, mount_id: String, logical_path: LogicalPath, reason: UnavailableReason }` | Single authoritative resolution returned by `NamespaceRouter::resolve`. |
| `UnavailableReason` | `crates/notes-peer/src/plugins/router.rs` | `NotCompiled` \| `DisabledInGroup` | Explains cleanly why a synced virtual path cannot be opened on this device. |

---

## 3. Unified Client Selection & Extension Entities (`apps/ios/SpitiPluginKit/` & `apps/ios/Spiti/`)

### `WorkspaceSidebarSelection` (Complete Unification — deletes `.note(path:)` and `.home` fork)
```swift
enum WorkspaceSidebarSelection: Hashable, Sendable {
    static let home: Self = .path("/")

    case agent
    case search
    case path(String)          // Canonical LogicalPath ("/" = root/home, Loro note, or plugin mount)
    case newDraft(NewNoteDraft)
    case web(url: String)
    case whatsNew(markdown: String)
    case pendingUpdates
}
```
- `WorkspaceDestination.file(...)` is likewise unified to `WorkspaceDestination.path(logicalPath: String, ...)` so compact iPhone `NavigationStack` push navigation routes virtual plugin paths identically to Loro notes.
- `WorkspaceLayoutController.reconcileDeletedNotes` and `sanitizeAgainstStore` validate `.path(logicalPath)` against `NamespaceRouter` (retaining existing Loro paths AND any mounted/unavailable plugin path instead of evicting them to `.home`).

### `WorkspaceSidebarNode`
- Removes dual `notePath` storage-path field; `logicalPath: String` is the single path identifier, plus `provider: NodeProvider` (`.loro`, `.plugin(id:resourceKind:)`, `.unavailablePlugin(id:)`) and `isLazyContainer: Bool`.
- Loro-only lookups (e.g., `unseenKindByNodeID`, `WorkspaceDocumentScreen`) resolve `logicalPath` → `storagePath` at the Loro boundary via `LogicalPathCatalog`.

### `InspectorSubject` (Decouples `.inspector(isPresented:)` from Loro-only `WorkspacePropertiesInspectorController.Target`)
```swift
struct InspectorSubject: Equatable {
    let logicalPath: String
    let loroTarget: WorkspacePropertiesInspectorController.Target? // nil on virtual plugin paths
}
```
- `WorkspacePropertiesInspectorController.canPresent` is `true` whenever `loroTarget != nil` OR at least one enabled plugin provides an inspector tab for `logicalPath`.

### `WorkspaceMentions` & `MentionEntity` (Single Canonical Parser)
- Extends `apps/ios/Spiti/WorkspaceMentions.swift::WorkspaceMentionSpan` to represent:
  - `.householdMember(UUID)` → `[@Display Name](household-member:<uuid>)`
  - `.pluginEntity(pluginId: String, entityId: String)` → `[@handle](spiti-entity:<plugin-id>:<entity-id>)`
- `MentionEntity`: `{ id, pluginId, handle, displayName, section: MentionSection (.activeEphemeral | .permanent | .people), statusText, statusTone }`.
- `.pluginEntity` NEVER writes to `.household.json`.

### `SegmentedBlock` Extension (`apps/ios/Spiti/SegmentedDocumentCodec.swift`)
- Adds `case pluginBlock(language: String, source: String)` to `SegmentedBlock`.
- Extracted by `SegmentedDocumentCodec.parse(_:registeredFenceLanguages:)` ONLY when `language` is in the active enabled `registeredFenceLanguages: Set<String>`; unregistered/disabled languages stay inside `.prose` as normal code blocks.

### Reused Primitives (Zero Duplication)
- **Live subitem presence**: `WorkspaceStore.activePresenceByPath` / `presenceByPath` (`Presentity::External` + `PresenceActivity::Working { status }`), resolved by `ChecklistItemRow`'s callers (`SegmentedChecklistSection`, `TodosView`, `SegmentedInlineViewSection`) and passed in as an optional `presenceBadge: ChecklistPresenceBadge?`.
- **Read-only plugin metadata**: `WorkspaceStore.pathMetadata` (`PathMetadataStore` with existing `PathMetadataSource.plugin(String)`).
