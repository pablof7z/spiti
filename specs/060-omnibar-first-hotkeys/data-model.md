# Data Model: Omnibar-First Hotkeys & Unified Editor Settings

## `CanonicalLogicalPath` Containment Primitive
- `func isEqualOrDescendant(of ancestor: CanonicalLogicalPath) -> Bool`
  - Returns `true` when `self == ancestor`, `ancestor.isRoot`, or `ancestors.contains(ancestor)`.

## `WorkspaceStore.WorkspaceChangeEvent`
- `.contentChanged`
- `.pathsMoved(storage: [String: String], logical: [CanonicalLogicalPath: CanonicalLogicalPath])` — emitted by `moveNode`, translating both note moves and (for directories) the moved directory's own logical path.
- `.logicalPathsRemoved([CanonicalLogicalPath])` — emitted by `softDelete`, `deleteViewNote`, and `updateNoteProperties` (when `.setArchived(true)` persists), using pre-mutation `pathCatalog.canonicalLogicalPath(forStorage:)`.
- `.layoutDeleted(WorkspaceLayoutID)` — emitted by `deleteLayout(id:)`.

## `KeymapStore` Lifecycle Mutations (Domain-Only, Opaque `CanonicalLogicalPath`)
- `prunePathOverrides(for paths: [CanonicalLogicalPath])`: ignores `.root`; removes `.path`, `.scopedCommand`, `.quickAction`, and `.template` overrides where any referenced path satisfies `isEqualOrDescendant(of: prunedPath)`.
- `rekeyPathOverrides(mapping: [CanonicalLogicalPath: CanonicalLogicalPath])`: re-keys `.path`, `.scopedCommand`, `.quickAction`, and `.template` overrides and updates matching `LauncherPreset.spec.scopePath` values.

## `WorkspacePool` Wiring
- Single `store.addChangeObserver` closure switching on `WorkspaceStore.WorkspaceChangeEvent` and calling `KeymapStore.shared.prunePathOverrides(for:)`, `rekeyPathOverrides(mapping:)`, or `pruneOverride(for: .command(id: CommandID.switchLayout(id:)))`.

## `CommandID` & `CommandRegistry` Addition
- `CommandID.resetAllHotkeys = "settings.reset-all-hotkeys"`
- Registered in `CommandRegistry.builtIns` with `.global` scope, `.dynamicShortcutsMenu` registration host, default `nil`, `isMacOnly: false`.

## `SettingsDestination` Simplification
- Removes `.appearance` and `.hotkeys`.
- Retains `.editor` on both iOS/iPadOS and Mac Catalyst.
