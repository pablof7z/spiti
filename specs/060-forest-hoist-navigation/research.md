# Research: Forest & Hoisted Sidebar Navigation

## 1. Retiring `/README.md` as a Synthetic Super-Root

- **Decision**: Remove root `README.md -> LogicalPath("/")` mapping from `crates/notes-peer/src/logical_path.rs` and `crates/notes-peer/src/workspace_path.rs`. Only subfolder index files (`<dir>/README.md` where `parent_dir` is non-empty and `<dir>.md` does not exist) map to `/<dir>`. `LogicalPath::root()` (`"/"`) represents strictly the forest namespace (for root `.settings.json` scope, path-prefix queries `under "/"`, and relative path anchoring) and is never a creatable or editable note.
- **Rationale**: Treating root `README.md` as a special super-root forced hardcoded `isRoot` / `README.md` forks across Rust (`logical_path.rs`, `workspace.rs`, `group_mobile.rs`, `tree_edit.rs`) and Swift (`WorkspacePath.swift`, `WorkspaceSidebarSelection.home`, `WorkspaceSplitView.swift`, `WorkspaceSidebarOutlineView.swift`). Making top-level pages equal peers in a forest deletes those special cases at the source.
- **Alternatives considered**:
  - *Keep `README.md -> /` as an alias alongside `/home`*: Rejected — creates a dual-path compatibility shim and breaks the forest invariant.
  - *Retire subfolder `<dir>/README.md` at the same time*: Rejected — out of scope and would break existing folder notes synced from external directories; subfolder index resolution is already cleanly encapsulated in `PathResolver`.

## 2. Group `start_page` Setting & Idempotent `README.md -> /home` Migration

  - **In `crates/notes-peer/src/start_page.rs`**:
    - Single owning boundary for:
      1. Reading/writing `"start_page"` (canonical non-root `LogicalPath`, defaulting to `"/home"`) in root `.settings.json` (`SettingsPath::from_scope_path("/")`).
      2. Seeding `start_page: "/home"` and creating `home.md` (`# Home\n`) when a new household group is created (`LocalNotes::create_group`).
      3. Idempotently migrating any legacy root `README.md` internally inside `notes-peer` on `open`, `open_with_folder`, and post-sync (never exposed in public FFI, and skipped for `open_with_local_directory` where `SETTING_APPLY_IGNORE_RULES` is set so arbitrary local git repos are never mutated):
         - Move `README.md` in `WorkspaceCatalog` to `home.md` if `/home` does not exist, or to a non-colliding top-level path (`select_note_storage_path("", "home", &existing)`, e.g. `home-2.md`) if `/home` already exists — preserving the Loro document UUID and full edit history.
         - Rewrite any relative links pointing to/from the moved document via `link_rewrite`.
         - If `"start_page"` is unset in root `.settings.json`, set it to `"/home"`.
      4. Resolving the effective start page storage path (configured `start_page` → fallback to `"/home"` → fallback to first available top-level note) and providing a single shared note-room prioritization helper used by both `workspace.rs` and `group_mobile.rs`.
    - Swift `LayeredSettings.swift` (`SettingsNode`) already preserves unknown `.settings.json` keys via `raw: [String: SettingsJSONValue]`; `WorkspaceStore` reads/writes `start_page` exclusively through `LocalNotes` FFI with zero Swift-side JSON schema duplication.
- **Rationale**: Putting `start_page` in root `.settings.json` reuses the existing Loro-synced `SETTINGS_ROOM` CRDT merge path (just like `layouts_by_person` and `plugins.enabled`), automatically syncing across iOS, Mac, Android, and CLI without a new Loro room or schema migration.
- **Alternatives considered**:
  - *Store `start_page` in local-only settings*: Rejected — Pablo's decision specifies storing the group's default start page in synced `.settings.json`.
  - *Copy `README.md` text into a new `home.md` and delete `README.md`*: Rejected — loses Loro document UUID and edit history; moving the catalog entry preserves both.

## 3. Eliminating `.home` Dual Path in iOS Navigation

- **Decision**: Remove `.home` from `WorkspaceSidebarSelection` and remove the synthetic `.home` row from `WorkspaceSidebarOutlineView`. Every page — including `/home` (or any custom `start_page`) — is selected as `.note(path:)` and appears as a normal top-level peer in the `Notes` section. "Go Home" (`⌘1`, initial launch, fallback on delete) resolves `store.resolvedStartPageStoragePath` and opens `.note(path:)`.
- **Rationale**: Eliminates every `WorkspacePath.isRoot(path) ? .home : .note(path: path)` fork in `WorkspaceSplitView`, `WorkspaceViews`, `WorkspaceNavigator`, `WorkspaceSidebarOutlineView`, and `WorkspaceLayoutModels`.
- **Scope Fence**: The `.search` row in `WorkspaceSidebarOutlineView` (`.top` section in `.fullSidebar`) and `OutOfScopeBannerView` are left untouched so the sibling worktree (`feat/remove-scope-banner-and-sidebar-search`) can remove them cleanly without merge conflicts.

## 4. Flat Top-Level Sidebar at Rest & Auto-Hoist on Any Top-Level Container

- **Decision**:
  1. **Flat depth-1 at rest**: In `WorkspaceSidebarOutlineView`, when `activeHoistContext == nil` and `!isMultiRoot` and `mode != .pathMultiPicker`, `applyNotesSectionSnapshot()` appends only top-level `nodesToShow` (depth 0 in the section snapshot) without appending children, and `configureCell` suppresses disclosure carets (`isVisible: false`). Unseen indicators pass `expandedNodeIDs: []` for flat-forest mode so containers with unseen descendants always display the unread indicator.
  2. **Auto-hoist on any top-level container**: Replace `WorkspaceSidebarTree.longestPrefixPinnedContainer` with `WorkspaceSidebarTree.topLevelHoistContainer(forNotePath:in:)`, which returns `chain.first` whenever the top-level ancestor has non-empty `children` (regardless of whether it is pinned). Update `WorkspaceSidebarHoistState` to auto-hoist whenever navigating to a top-level container or any of its descendants (via sidebar tap, pinned item, wikilink, or Search/Launcher), de-hoist on leaf top-level pages or when the user taps `<Group Name>` in the breadcrumb, and re-hoist when jumping across top-level containers.
  3. **Native Breadcrumb Header (`<Group Name> > <Container>`)**: Extend the existing native `UICollectionViewListCell` section header (`SidebarBreadcrumbHeaderContentView`) with native `UIButton` controls inside a `UIStackView`:
     - Leading `UIButton` (`<Group Name>`, `accessibilityIdentifier: "sidebar-hoist-breadcrumb-root"`) invoking `onSelectHoistRoot(nil)` to de-hoist back to the flat top-level forest.
     - `UIImageView` (`chevron.right` SF Symbol).
     - Trailing `UIButton` (optional icon/emoji + `<Container Title>`, `accessibilityIdentifier: "sidebar-hoist-root-<notePath>"`) invoking `onOpenHoistRoot(notePath)` to open the container page itself while remaining hoisted.
- **Rationale**: Reuses the existing `UICollectionView` + `UICollectionLayoutListConfiguration(.sidebar)` + `UICollectionViewListCell` + `NSDiffableDataSourceSectionSnapshot` infrastructure with zero hand-rolled list or chrome mimics, and keeps `Pinned` visible above `Notes` in both states.
