# Contracts: Start Page & Hoisted Sidebar Navigation

## 1. Rust UniFFI Contract (`crates/notes-peer/src/ffi.rs`)

New methods on `LocalNotes`:

```rust
/// Returns the group's configured start page logical path from root `.settings.json`
/// (defaults to `"/home"` when unset or invalid).
pub fn start_page(&self) -> Result<String, WorkspaceError>;

/// Persists a non-root logical path (e.g. `"/home"`, `"/dashboard"`) as `start_page`
/// in root `.settings.json`, notifies local observers, and nudges peer sync.
/// Rejects `"/"` and invalid paths with `WorkspaceError::Save`.
pub fn set_start_page(&self, logical_path: String) -> Result<(), WorkspaceError>;

/// Resolves the storage path of the group's start page (falling back to `/home`
/// or the first available top-level note if the configured page does not exist).
pub fn resolved_start_page_path(&self) -> Result<Option<String>, WorkspaceError>;
```

Internal lifecycle (never exposed in FFI; owned exclusively by `crates/notes-peer/src/start_page.rs`):
- `LocalNotes::create_group`: creates the group, seeds `start_page: "/home"` in root `.settings.json`, and creates `home.md` (`# Home\n`) so new groups immediately open on `/home`.
- `LocalNotes::open`, `LocalNotes::open_with_folder`, and post-sync workspace convergence: automatically run idempotent `README.md -> /home` migration (or non-colliding `home-N.md` if `/home` already exists) when the store belongs to a synced household group, and skip it for `open_with_local_directory` checkouts. No client layer (iOS, Mac, Android, CLI) invokes or knows about `README.md` migration.

## 2. CLI / Host Contract (`crates/spiti-host/src/tree_edit.rs`)

- Targeting `"/"` for note creation, editing, or deletion returns a blocked response (`status: "forbidden_path"`, message explaining `"/"` is the forest namespace, not a note).
- Top-level notes (`/home`, `/books`, …) are ordinary peer notes that can be created, edited, moved, archived, or deleted without special root exemptions.

## 3. iOS / Mac Catalyst UI Contract (`apps/ios/Spiti/`)

- `WorkspaceSidebarOutlineView` (backed by `UICollectionView` + `UICollectionLayoutListConfiguration(.sidebar)` + `UICollectionViewListCell`):
  - Accepts `groupTitle: String` (e.g. `"Personal"`).
  - Unhoisted (at rest, default layout): `.notes` section renders strictly depth-1 top-level `WorkspaceSidebarNode`s with no child items in the section snapshot and no disclosure carets.
  - Hoisted (`hoistRootPath != nil`):
    - `.pinned` section remains visible above `.notes`.
    - `.notes` supplementary header (`UICollectionViewListCell` with `SidebarBreadcrumbHeaderContentView`) renders:
      - Leading native `UIButton` with `<Group Name>` (`accessibilityIdentifier: "sidebar-hoist-breadcrumb-root"`) → calls `onSelectHoistRoot(nil)`.
      - `UIImageView` (`chevron.right`).
      - Trailing native `UIButton` with optional icon + `<Container Title>` (`accessibilityIdentifier: "sidebar-hoist-root-<notePath>"`) → calls `onOpenHoistRoot(notePath)`.
    - `.notes` section renders `activeHoistContext.children` starting at depth 0 as a normal expandable outline tree (with disclosure carets on children that have their own children).
- `WorkspaceSidebarSelection`:
  - `.home` case is removed; all notes (including `/home` and custom `start_page`) are represented uniformly as `.note(path:)`.
