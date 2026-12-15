# Research: Archive Items (Recursive Soft-Hide)

**Feature**: `046-archive-items`  
**Date**: 2026-12-15

## 1. Frontmatter Representation (`archived: true`)

- **Decision**: Model `archived` as a built-in boolean YAML frontmatter key in `NoteDocument.swift`, mirroring the existing `pinned` property (`isPinned` / `settingPinned(_:)`). Parse case-insensitive `"true"` as directly archived; setting archived to `false` removes the `archived` key from frontmatter so active notes stay clean. Ignore `archived: true` on root `README.md`.
- **Rationale**: Matches Constitution Principle III (plain-Markdown source of truth readable/editable by household members and external tools) and Principle IV (reversible changes). Reuses `NoteDocument.changingRawScalarProperty` and existing CRDT sync without any schema migration or Rust changes.
- **Alternatives considered**:
  - *Database-only archive table in SQLite / `.settings.json`*: Rejected because it hides state from plain Markdown files and diverges from Pablo's explicit `archived: true` frontmatter requirement.
  - *Moving files into an `archived/` directory*: Rejected because it breaks existing relative/absolute Markdown links and changes canonical paths.

## 2. Recursive Path Inheritance & Ancestor Precedence

- **Decision**: Compute effective archive state in `WorkspaceIndex.assemble(_ pages:)` in two linear passes:
  1. Collect all directly archived notes (excluding root `README.md`) and map each note's lowercased `WorkspacePath.companionDirectory(for: path)` (when non-empty) to its canonical path.
  2. For each page, walk ancestor directory prefixes from outermost to innermost (e.g., for `a/b/c.md`, check `a`, then `a/b`; for `a/b/README.md`, check `a`). The first match (excluding self) becomes `archivedAncestorPath`.
  - Effective `isArchived = isDirectlyArchived || (archivedAncestorPath != nil)`.
  - Selecting the **outermost** archived ancestor ensures that if both `a/README.md` and `a/b/README.md` are archived, a child `a/b/c.md` points to the ancestor whose unarchiving actually restores visibility, and ancestor archive always wins over any descendant `archived: false`.
  - Because `companionDirectory` strips `.md` or `/README.md` and prefix matching checks exact directory segments (separated by `/`), `projects/gym.md` (`companionDirectory = "projects/gym"`) matches `projects/gym/notes.md` but never matches `projects/gym-2.md` or `projects/gym-equipment/README.md`.
- **Rationale**: O(N · pathDepth) = O(N) total work inside `WorkspaceIndex.assemble`, preserving `PageCache` per-page parse caching without modifying child files or introducing O(N²) rescans.
- **Alternatives considered**:
  - *Writing `archived: true` into every child file on archive*: Rejected because it causes noisy bulk CRDT edits, loses distinction between directly and inherited archived items, and makes unarchiving error-prone.
  - *Nearest archived ancestor instead of outermost*: Rejected because unarchiving a nested archived parent while an outer ancestor remains archived would leave the child still archived.

## 3. Query & Filter Model (`ArchiveFilterMode`)

- **Decision**: Add `enum ArchiveFilterMode: String, Codable, CaseIterable, Hashable, Sendable { case exclude, include, only }` as a top-level optional property `var archived: ArchiveFilterMode = .exclude` on `SavedView` (omitted from encoded JSON when `.exclude` for full backwards compatibility with existing Saved Views and CLI queries).
  - In `SavedViewEvaluator`: apply `archived` mode across all five presentations (`notes`, `todos`, `calendar`, `contacts`, `kanban`) before evaluating `FilterGroup` rules:
    - `.exclude`: skip effectively archived items (unless the `FilterGroup` explicitly queries `property:archived`, in which case treat as `.include` so explicit property rules still work).
    - `.include`: evaluate both active and archived items.
    - `.only`: evaluate only effectively archived items.
  - `apps/backend/search-engine/main.swift` compiles the exact same `SavedViewModels.swift`, `WorkspaceIndex.swift`, and `SavedViewEvaluator.swift`, so `spiti search` CLI inherits archive filtering automatically (with `{"archived":"include"}` / `{"archived":"only"}` JSON support).
- **Rationale**: A top-level query option avoids awkward interactions with `any` (OR) filter groups, keeps existing Saved View JSON 100% backwards-compatible, and gives one uniform control across Notes, Todos, Calendar, Contacts, Kanban, Search, and CLI search.
- **Alternatives considered**:
  - *Adding `.archived` as a `FilterField` inside `FilterGroup`*: Rejected because placing an archive rule inside an `OR` (`match: .any`) group produces ambiguous semantics and requires extra boilerplate in `FilterCriterionEditorState`.

## 4. Read-View Link Lists & Trailing Swipe Action

- **Decision**:
  - In `MarkdownReadView.extractLinkListItem` / `partitionUnorderedList`: skip list items whose resolved `WorkspaceEntrySummary?.isArchived == true` so archived targets disappear from default read-view link lists (like `Projects`) while the Markdown bullet line remains untouched in the parent note's source.
  - In `NativeMarkdownLinkListView` (`UICollectionView` + `UICollectionLayoutListConfiguration` + `UICollectionViewListCell`), extend `swipeActions(at:edge:)` on `.trailing` to return `[removeAction, archiveAction]` (`UIContextualAction`, `title: "Archive"`, `image: UIImage(systemName: "archivebox")`, `backgroundColor: .systemIndigo`, `performsFirstActionWithFullSwipe: false`) whenever the link resolves to an archivable workspace note (not external URL, not root `README.md`, and target note is not locked).
  - Tapping `Archive` invokes an `onArchiveLink: ((String) -> Void)?` callback wired to `sync.setArchived(true, path: targetPath)`—never mutating the parent note.
- **Rationale**: Directly fulfills Pablo's screenshot workflow (`Projects` swipe), reuses the real `UICollectionViewListCell` trailing `UISwipeActionsConfiguration`, and preserves hand-written links in Markdown source so unarchiving restores the row in its exact original position.
- **Alternatives considered**:
  - *Removing the bullet line from `Projects.md` on Archive*: Rejected by Pablo ("leave as-is, don't manually remove them").
  - *Custom SwiftUI swipe gesture wrapper*: Rejected—violates native UI rules; `NativeMarkdownLinkListView` already uses native `UISwipeActionsConfiguration`.

## 5. Sidebar Tree, Unread Indicators, Quick Open, Autocomplete, and Title Display

- **Decision**:
  - Add `isDirectlyArchived: Bool` to `WorkspaceSidebarTree.SidebarSignature` so toggling `archived: true` on any parent note invalidates the cached sidebar tree immediately.
  - Filter out `entry.isArchived` in `WorkspaceSidebarTree.build(from:textForPath:)`, `WorkspaceSidebarTree.unseenKindByNodeID(...)`, `QuickOpenView` (`store.index.entries`), `SegmentedAutocompletePopover`, and all default `WorkspaceIndex` collections (`pinnedItems`, `recentItems`, `dueSoonItems`, `contacts`, `directoryCards`, `allTags`, `contactTags`, `search`).
  - Provide `WorkspaceEntrySummary.displayTitle` (returns `"\(title) (Archived)"` when `isArchived`, else `title`) and a shared helper `WorkspaceArchiveDisplay.titled(_:isArchived:)` used in note headers, open tab titles (`WorkspaceTabStripView`), Search/Saved View result rows, Kanban cards, Todos headers, Calendar items, Contacts rows, and `spiti-search-engine` output.
  - When viewing an archived note directly in `WorkspaceViews`, display a compact native status bar (standard SwiftUI `HStack` with `Label` and bordered `Button("Unarchive")` for directly archived notes, or `Button("Open <Ancestor>")` for ancestor-archived notes, using system `.secondarySystemGroupedBackground`—no `.ultraThinMaterial` chrome) and offer `Archive` / `Unarchive` in the existing native `Menu` (`note-actions`).
- **Rationale**: Keeps every single surface consistent with zero stale caches, zero fake native chrome, and immediate visual clarity (`(Archived)`) whenever an archived item is displayed.
- **Alternatives considered**:
  - *Mutating `WorkspaceEntrySummary.title` directly to append `(Archived)`*: Rejected because `title` is used for alphabetical sorting, breadcrumb reconstruction, and wikilink fallbacks; a dedicated `displayTitle` keeps sorting and editing clean while ensuring every UI display shows `(Archived)`.
