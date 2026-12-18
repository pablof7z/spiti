# Archive items (recursive soft-hide)

Spec 046 lets household members mark any non-root note `archived: true` in YAML frontmatter (via the link-list row context menu `Archive`, the note `...` menu, Command Palette, Quick Open context menu, or Properties), recursively hiding the item and everything under its companion directory across all everyday listings, search, filters, sidebar, Quick Open, autocomplete, and `spiti search` CLI, while allowing explicit inclusion (`Exclude` / `Include` / `Only`) in Search, Views, and CLI search with `(Archived)` shown on displayed titles and one-tap `Unarchive` (or navigation to the outermost archived ancestor).

## Sub-features

- `frontmatter-archive` — `archived: true` YAML frontmatter parsing/writing in `NoteDocument`, with root `README.md` protection.
- `recursive-inheritance` — companion-directory recursive inheritance in `WorkspaceIndex.assemble` (sibling-prefix safe, ancestor always wins, outermost archived ancestor resolution).
- `context-menu-archive` — `Archive` `UIAction` in `SegmentedLinkListSection` row context menus (trailing swipe is `Remove` only), hiding archived links in the rendered list while keeping Markdown source intact.
- `default-exclusions` — archived items omitted by default from Sidebar (and unread dots), Search, Views (all 5 presentations), Quick Open, autocomplete, Pinned/Recent/Due-soon, Contacts, tag counts, directory cards, and `spiti search`.
- `archive-filter-and-unarchive` — `ArchiveFilterMode` (`Exclude` / `Include` / `Only`) via `ArchivedFilterCriterionView` (`.insetGrouped` `List` drill-down inside `FilterBuilderPopover`), `(Archived)` title display across surfaces, and `ArchivedNoteStatusBar` (`Unarchive` / `Open <Ancestor>`).

## How to get to it (user POV)

- Right-click or long-press any workspace link row in a note's link list (`SegmentedLinkListSection`) and choose `Archive`.
- Open any non-root note or View (including Kanban, Calendar, Todos, Notes), tap `...` (`note-actions`), and choose `Archive`, `Unarchive`, or `Open Archived Parent` (or run `Archive Note` / `Unarchive Note` from Command Palette or Quick Open's context menu).
- Open Properties (`⌥⌘I` inspector on Mac Catalyst, or `...` → `Properties` sheet on iPhone) to toggle `Archived`.
- Open Search or any View → tap the `Filters` button → tap `Archived` → choose `Include` or `Only`.
- Run `spiti --group <GROUP> search --view -` with `{"archived":"include"}` or `{"archived":"only"}`.

## Driving it with verify-spiti.sh

Preconditions: `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes.

- **Archive unit, exclusion, and native UIKit hierarchy suite**: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive archive-items --platform ios --config Debug` → `ArchiveItemsTests` and `MarkdownReadParserTests` pass all frontmatter, recursive inheritance, default-exclusion, `ArchivedFilterCriterionView` (verifying `.insetGrouped` `List` with no `UISegmentedControl`), and `ArchivedNoteStatusBar` assertions (`tests_failed: 0`).
- **CLI search evaluator parity**: `swift test --package-path build/spiti-search` (when `build/spiti-search` is built) → `ViewQueryTests.testCanonicalArchivedModesAndRecursiveInheritance` passes for `exclude`, `include`, `only`, and invalid-mode rejection.

## Gotchas

- Root `README.md` ignores `archived: true` and never offers `Archive` in context menus, `...` menus, Command Palette, or Properties.
- `spiti list` CLI intentionally remains a raw path listing in v1; archive filtering in the CLI applies to `spiti search`.
- `property:archived` explicit rules automatically opt into `.include` even when `archived` is omitted (`.exclude`).
