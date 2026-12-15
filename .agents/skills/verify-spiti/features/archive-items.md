# Archive items (recursive soft-hide)

Spec 046 lets household members mark any non-root note `archived: true` in YAML frontmatter (via a trailing `Archive` swipe action on read-view link lists, the note `...` menu, or inline properties), recursively hiding the item and everything under its companion directory across all everyday listings, search, filters, sidebar, Quick Open, autocomplete, and `spiti search` CLI, while allowing explicit inclusion (`Exclude` / `Include` / `Only`) in Search, Saved Views, and CLI search with `(Archived)` shown on displayed titles and one-tap `Unarchive` (or navigation to the outermost archived ancestor).

## Sub-features

- `frontmatter-archive` — `archived: true` YAML frontmatter parsing/writing in `NoteDocument`, with root `README.md` protection.
- `recursive-inheritance` — companion-directory recursive inheritance in `WorkspaceIndex.assemble` (sibling-prefix safe, ancestor always wins, outermost archived ancestor resolution).
- `swipe-to-archive` — trailing `Archive` `UIContextualAction` alongside `Remove` in `NativeMarkdownLinkListView` (`UICollectionViewListCell`), hiding archived links in read view while keeping Markdown source intact.
- `default-exclusions` — archived items omitted by default from Sidebar (and unread dots), Search, Saved Views (all 5 presentations), Quick Open, autocomplete, Pinned/Recent/Due-soon, Contacts, tag counts, directory cards, and `spiti search`.
- `archive-filter-and-unarchive` — `ArchiveFilterMode` (`Exclude` / `Include` / `Only`) segmented `Picker` in `FilterBuilderPopover`, `(Archived)` title display across surfaces, and `ArchivedNoteStatusBar` (`Unarchive` / `Open <Ancestor>`).

## How to get to it (user POV)

- Swipe left on any workspace link row in a note's read-view link list (such as `Projects`) and tap `Archive`.
- Open any non-root unlocked note, tap `...` (`note-actions`), and choose `Archive`, `Unarchive`, or `Open Archived Parent`.
- Open inline Properties on an archived note to toggle `Archived`.
- Open Search or any Saved View → tap the `Filters` button → set `Archived` to `Include` or `Only`.
- Run `spiti --group <GROUP> search --view -` with `{"archived":"include"}` or `{"archived":"only"}`.

## Driving it with verify-spiti.sh

Preconditions: `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes.

- **Archive unit, exclusion, and native UIKit hierarchy suite**: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive archive-items --platform ios --config Debug` → `ArchiveItemsTests` passes all frontmatter, recursive inheritance, default-exclusion, and `UIHostingController` runtime hierarchy assertions (`UICollectionView`/`UICollectionViewListCell`/`UIContextualAction`, `UISwitch`, `UISegmentedControl`, `ArchivedNoteStatusBar`).
- **CLI search evaluator parity**: `swift test --package-path build/spiti-search` → `SavedQueryTests.testCanonicalArchivedModesAndRecursiveInheritance` passes for `exclude`, `include`, `only`, and invalid-mode rejection.

## Gotchas

- Root `README.md` ignores `archived: true` and never offers `Archive` in swipe actions, menus, or inline properties.
- `spiti list` CLI intentionally remains a raw path listing in v1; archive filtering in the CLI applies to `spiti search`.
- `property:archived` explicit rules automatically opt into `.include` even when `archived` is omitted (`.exclude`).
