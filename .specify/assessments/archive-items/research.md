# Idea Research: Archive Items (Recursive Soft-Hide)

- **Slug**: archive-items
- **Created**: 2026-12-15
- **Evidence confidence (overall)**: high

## Users & Demand

- **Direct primary-user request with live workflow trigger**: Pablo requested recursive item archiving while actively trying to retire a project row (`Temporary Training & Gym Space`) in the Spiti+ iOS `Projects` view, where the only trailing swipe option is `Remove` — [source: `.specify/assessments/archive-items/intake.md`, attached iOS screenshot] (cited, high)
- **Observed workaround in personal Spiti+ workspace**: Pablo's own personal workspace already uses a manual `projects/archived/` folder convention (referenced in global user rules: "Do not auto-create a new project folder or revive one under `projects/archived/`"), confirming real, recurring demand for keeping inactive projects out of active views without deleting them — [source: global user preferences / workspace conventions] (cited, high)
- **Cross-surface expectations**: The request explicitly calls out skipping archived items from "listings and search and filters in general (unless an explicit filter that says to include things archived)" and applying recursively to "anything under that path" — [source: `.specify/assessments/archive-items/intake.md`] (cited, high)
- **Multi-member household impact**: Spiti+ is a shared household app; archiving a shared project or note via synced Markdown frontmatter affects all household members' views rather than being a per-device local mute — [source: `specs/002-collaborative-ios-notes/spec.md` / CRDT sync model; multi-member reaction is ASSUMPTION] (assumption, medium)

## Prior Art

- **Internal — Boolean frontmatter properties (`pinned: true`)**: `NoteDocument.swift` already implements `pinned` as a first-class boolean YAML frontmatter property (`isPinned`, `settingPinned(_:)`) that is parsed into `WorkspaceEntrySummary.isPinned` and filtered in `WorkspaceIndex` (`pinnedItems`, `recentItems(excludingPinned:)`) — [source: `apps/ios/Spiti/NoteDocument.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`] (cited, high)
- **Internal — Companion directory / subtree ownership (`WorkspacePath.companionDirectory`)**: Spiti+ already has a canonical recursive path-subtree model used by `WorkspaceScope.contains(path:)` and `WorkspaceIndex.directoryCards`:
  - `projects/foo/README.md` owns `projects/foo/*`
  - `projects/foo.md` owns `projects/foo/*` (companion directory without needing a folder move)
  - `README.md` owns `""` (workspace root)
  This directly matches Pablo's mental model ("the archive would apply to anything under that path") — [source: `apps/ios/Spiti/WorkspacePath.swift#L69-L82`, `apps/ios/Spiti/WorkspaceScope.swift#L25-L38`] (cited, high)
- **Internal — Unified search & filter engine (`SavedViewEvaluator` + `spiti-search-engine`)**: Search (`SearchView.swift`), Saved Views (`SavedViewDetailView.swift`), Kanban, Todos, Calendar, Contacts, and the CLI `spiti search` command all route through `WorkspaceIndex` + `SavedViewEvaluator` (the CLI spawns the compiled Swift `spiti-search-engine` binary). Adding archive-aware filtering to `WorkspaceIndex` and `SavedViewEvaluator` therefore covers both iOS/Mac UI and `spiti search` in one place — [source: `apps/ios/Spiti/SavedViewEvaluator.swift`, `apps/ios/Spiti/SearchView.swift`, `apps/backend/src/bin/spiti_commands/search.rs`] (cited, high)
- **Internal — Trailing swipe action in `MarkdownReadView`**: The red `Remove` button shown in the screenshot is `MarkdownLinkListContainer`'s trailing `UIContextualAction` in `apps/ios/Spiti/MarkdownReadView.swift#L1486-L1509`. Today, `Remove` deletes the bullet line from the parent Markdown note (not the linked file itself). Adding `Archive` here introduces a different target: mutating the *linked* note's frontmatter rather than the parent bullet (or optionally also hiding archived links in read view) — [source: `apps/ios/Spiti/MarkdownReadView.swift#L1486-L1509`] (cited, high)
- **Internal — Agent session archiving**: `AgentModels.swift` / `specs/019-shared-household-agent/` already use `status: archived` to hide finished agent sessions from active lists without deleting records, establishing the "archive = hidden by default, non-destructive" pattern in Spiti+ — [source: `apps/ios/Spiti/AgentModels.swift#L7`, `specs/019-shared-household-agent/data-model.md#L28`] (cited, medium)
- **External — Markdown PKM & productivity apps**: Obsidian, Logseq, Bear, Apple Notes, Things, and Notion handle archiving via one of two patterns: (a) moving files into an `Archive/` folder (breaks relative links and changes paths), or (b) a frontmatter/metadata flag (`archived: true` / archive state) that preserves paths and links while filtering default queries. Keeping paths stable avoids breaking wikilinks, Markdown links, CLI paths, and synced references — [ASSUMPTION based on standard PKM patterns] (assumption, high)

## Market & Context

- **Current workarounds and their cost**:
  1. **Delete / Remove**: Destructive (or removes the link from the parent index note while leaving orphan files behind in search, sidebar, todos, and calendar).
  2. **Move to an `archived/` subfolder**: Breaks existing relative/absolute Markdown links, changes canonical paths used by agents and Saved View `path:` rules, and requires manually moving companion directories.
  3. **Status property (`status: done` / `status: archived`)**: Only affects views that explicitly filter on `status`; does not hide items from Sidebar, Quick Open, Search, Todos, Calendar, Contacts, `directoryCards`, or link lists, and is not recursive over child notes.
- **Cost of doing nothing**: Active workspaces accumulate finished projects, past trips, old checklists, and stale tasks across Search, Todos, Calendar, Sidebar, and project index pages, forcing users to either delete history or tolerate growing noise.

## Data & Constraints

- **All surfaces that list, search, or filter items in Spiti+**:
  1. `WorkspaceIndex` derived collections: `entries`, `pinnedItems`, `recentItems`, `dueSoonItems`, `contacts`, `allTags`, `contactTags`, `directoryCards`, `todos`, `calendar` — [source: `apps/ios/Spiti/WorkspaceIndex.swift`] (cited, high)
  2. `SavedViewEvaluator` & `FilterField`: Search, Saved Views, Kanban, Todos, Calendar, Contacts, plus CLI `spiti search` — [source: `apps/ios/Spiti/SavedViewEvaluator.swift`, `apps/ios/Spiti/SavedViewModels.swift`] (cited, high)
  3. `WorkspaceSidebarTree`: Sidebar folder/note tree and `unseenKindByNodeID` unread dots — [source: `apps/ios/Spiti/WorkspaceSidebarTree.swift`] (cited, high)
  4. `QuickOpenView` / `QuickOpenModel` (`Cmd+K`) and `SegmentedAutocompletePopover` (link autocomplete) — [source: `apps/ios/Spiti/QuickOpenView.swift#L58`, `apps/ios/Spiti/SegmentedAutocompletePopover.swift#L109`] (cited, high)
  5. `MarkdownReadView` link lists (`MarkdownLinkListContainer`): manual Markdown bullet lists of links (like `Projects` in the screenshot) — [source: `apps/ios/Spiti/MarkdownReadView.swift#L696-L712`] (cited, high)
  6. `spiti list` CLI (`apps/backend/src/bin/spiti.rs#L626`): Rust-side path listing over daemon control socket (currently does not parse frontmatter) — [source: `apps/backend/src/bin/spiti.rs`] (cited, high)
  7. `NotePropertiesView` & `auto_hide_properties`: Frontmatter property editor and summary chips — [source: `apps/ios/Spiti/NotePropertiesView.swift`] (cited, high)
- **Constitution alignment**: Principle III ("For workflows that use Markdown as their source of truth, the files MUST remain readable and editable by household members") strongly favors plain YAML frontmatter (`archived: true`) over opaque database-only state. Principle IV ("Reliable and Reversible Changes") aligns with non-destructive archiving and easy unarchiving — [source: `.specify/memory/constitution.md`] (cited, high)
- **Performance / scaling invariants**: `WorkspaceSidebarTree` uses `SidebarSignature` to avoid full re-walks, and `WorkspaceIndex.PageCache` caches per-page parses. Recursive archive inheritance means changing `archived: true` on a parent note (`foo/README.md` or `foo.md`) changes the effective archived state of all descendants under `foo/` without editing those descendant files — the index and sidebar signature must account for this cleanly without O(N²) rescans — [source: `apps/ios/Spiti/WorkspaceSidebarTree.swift#L204-L237`, `AGENTS.md`] (cited, high)

## Evidence Against the Idea

- **Cross-cutting surface area & hidden-item confusion**: Archiving touches almost every read/query surface in Spiti+ (Index, Saved Views, Search, Sidebar, Quick Open, Autocomplete, Todos, Calendar, Contacts, Markdown link lists, CLI `list`). If any one surface forgets to filter archived items (e.g., overdue Todos or Calendar events from an archived project), the feature feels broken; conversely, if a user forgets an ancestor is archived, a child note can "vanish" unexpectedly with no obvious explanation unless the UI makes archived state discoverable and unarchivable.
- **Ambiguity on manual Markdown link lists (`Projects` screenshot)**: In `Projects`, the rows are hand-written Markdown links (`- [Temporary Training & Gym Space](...)`). Hiding an archived link row in read view means what you see in read mode diverges from what exists in edit mode — a user editing `Projects` will still see the bullet line, whereas removing the bullet line would lose the link if the item is later unarchived.
- **Root-note footgun**: Because `README.md`'s companion directory is `""` (the entire workspace), setting `archived: true` on root `README.md` would recursively hide the entire workspace if not explicitly disallowed or guarded.
- **CLI `spiti list` vs. Swift index split**: `spiti list` runs in Rust directly against `notes-peer` file paths without loading frontmatter, so making `spiti list` respect recursive `archived: true` adds frontmatter scanning to the Rust daemon/CLI or creates an inconsistency between `spiti list` and `spiti search`/iOS.

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should manual Markdown link lists (like `Projects`) hide links to archived notes in read view while keeping the line in Markdown source, or show them dimmed, or let the user toggle "Show archived"?]
- [NEEDS CLARIFICATION: Should `archived` be a dedicated `FilterField` (e.g. `archived` / "Include archived" toggle in Search & Saved Views) or also/only work via `property:archived`?]
- [NEEDS CLARIFICATION: What happens when a child note inside an archived folder explicitly sets `archived: false` — does ancestor archive always win, or can a descendant opt back in?]
- [NEEDS CLARIFICATION: Should `spiti list` CLI also skip archived paths by default (with `--include-archived`), or is CLI `spiti list` a low-level file listing while `spiti search` and UI views filter archived items?]
- [NEEDS CLARIFICATION: Where else besides Markdown link-list rows should "Archive" / "Unarchive" actions appear (e.g. note `...` menu, sidebar context menu, search result swipe, properties sheet)?]

## Sources

- `.specify/assessments/archive-items/intake.md` (local repo artifact)
- `.specify/memory/constitution.md` (local repo artifact)
- `apps/ios/Spiti/MarkdownReadView.swift` (local repo source)
- `apps/ios/Spiti/WorkspaceIndex.swift` (local repo source)
- `apps/ios/Spiti/WorkspacePath.swift` (local repo source)
- `apps/ios/Spiti/WorkspaceScope.swift` (local repo source)
- `apps/ios/Spiti/WorkspaceSidebarTree.swift` (local repo source)
- `apps/ios/Spiti/SavedViewModels.swift` (local repo source)
- `apps/ios/Spiti/SavedViewEvaluator.swift` (local repo source)
- `apps/ios/Spiti/SearchView.swift` (local repo source)
- `apps/ios/Spiti/NoteDocument.swift` (local repo source)
- `apps/ios/Spiti/NotePropertiesView.swift` (local repo source)
- `apps/ios/Spiti/QuickOpenView.swift` (local repo source)
- `apps/ios/Spiti/SegmentedAutocompletePopover.swift` (local repo source)
- `apps/backend/src/bin/spiti.rs` & `apps/backend/src/bin/spiti_commands/search.rs` (local repo source)
