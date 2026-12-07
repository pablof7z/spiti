# Phase 1 Data Model: Workspace Todos View

**Feature**: `013-todos-view` | **Date**: 2026-12-07

## Entities

### 1. `WorkspaceTodoItem`

Represents one non-empty unmarked Markdown checkbox extracted from a workspace `.md` file.

| Field | Type | Description |
| --- | --- | --- |
| `id` | `String` | Stable identity: `"\(pagePath)#\(lineLocation)"` (distinct even when two identical lines exist on the same page) |
| `pagePath` | `String` | Normalized workspace path (e.g. `"README.md"`, `"projects/project-1.md"`, `"crm/maria-garcia.md"`) |
| `lineLocation` | `Int` | UTF-16 character offset of the line start within `NoteDocument.body` (passed to `MarkdownBlocks.toggleAndSortChecklist`) |
| `occurrenceIndex` | `Int` | 0-based order of this unchecked item within its source page (preserves document order) |
| `indentLevel` | `Int` | Checklist nesting depth from `MarkdownBlock.indentLevel` (`0` = top-level, `1+` = nested sub-task) |
| `rawLineText` | `String` | Original Markdown line text (used as verification/relocation key for safe toggling under concurrent sync) |
| `displayText` | `String` | Clean, human-readable text rendered in the row (strips `- [ ]`, bold/italic/code syntax, converts `[@Name](household-member:uuid)` to `@Name`, and renders Markdown links using their label) |
| `itemTags` | `[String]` | Lowercased `#hashtags` found on this checkbox line via `WorkspaceHashtags.extract` |
| `effectiveTags` | `Set<String>` | Union of `itemTags` and parent page's `tags` (used for Tag filter matching) |
| `mentionedMemberIDs` | `[UUID]` | Household member UUIDs parsed from inline `[@Name](household-member:<uuid>)` spans on this line |
| `effectiveMemberIDs` | `Set<UUID>` | Union of `mentionedMemberIDs` and parent page's `assignedToMemberID` (used for Person filter matching) |
| `mentionedFallbackNames` | `[String]` | Human-readable fallback `@Name` strings for search matching even when offline or member is former |

**Extraction & Validation Rules**:
1. Input: `blocks = MarkdownBlocks.parse(NoteDocument(source).body)` for every path in `WorkspaceStore.paths`.
2. Include only blocks where `case .checklist(let checked, let indentLevel) = block.kind` and `checked == false`.
3. Fenced code blocks are parsed as `.codeBlock` by `MarkdownBlocks.parse` and automatically excluded.
4. Compute `displayText` by formatting `block.displayText` cleanly (handling inline `[@Name](household-member:uuid)`, inline Markdown links `[Label](target)`, and formatting markers via `NoteSummary.plainLine`).
5. Exclude any checkbox where `displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`.

---

### 2. `WorkspaceTodoPageGroup`

Represents one workspace page containing ≥1 matching `WorkspaceTodoItem`s.

| Field | Type | Description |
| --- | --- | --- |
| `id` | `String` | `pagePath` |
| `pagePath` | `String` | Normalized workspace path |
| `title` | `String` | Resolved page title (`WorkspaceEntrySummary.title`) |
| `icon` | `String?` | Optional frontmatter emoji from `NoteDocument.icon` |
| `isContact` | `Bool` | True when under `/crm/` (`WorkspacePath.isCRMPath`) |
| `directoryLabel` | `String?` | Parent folder display label (`WorkspaceEntrySummary.directoryLabel`, `nil` for root) |
| `topLevelFolder` | `String?` | First path segment when nested (e.g. `"projects"`, `"crm"`), `nil` for workspace root |
| `updatedAt` | `Date` | Synced page modification timestamp (`WorkspaceEntrySummary.updatedAt`) |
| `dueDate` | `Date?` | Parsed frontmatter `due: YYYY-MM-DD` date (`WorkspaceEntrySummary.dueDate`) |
| `pageTags` | `[String]` | Page-level `#hashtags` |
| `assignedToMemberID` | `UUID?` | Member UUID parsed from frontmatter `Assigned to` via `HouseholdMember.id(for:)` |
| `assignedToFallbackName` | `String?` | Fallback name from frontmatter `Assigned to` via `HouseholdMember.fallbackName(for:)` |
| `items` | `[WorkspaceTodoItem]` | Matching unchecked items in ascending `occurrenceIndex` (document order) |

**Invariant**: Only pages with `!items.isEmpty` are emitted in the grouped view result.

---

### 3. `TodoFilterState`

Combinable filter criteria applied with **AND** semantics across all active dimensions.

| Field | Type | Default | Matching Rule |
| --- | --- | --- | --- |
| `searchQuery` | `String` | `""` | Empty matches all. Non-empty matches literal case-insensitive substring OR `TypoQuery` (reused from `WorkspaceIndex.swift`) against: `item.displayText`, `page.title`, `page.pagePath`, `page.directoryLabel`, `item.effectiveTags`, `item.mentionedFallbackNames`, or `page.assignedToFallbackName`. If query starts with `#`, matches tag substring directly. |
| `due` | `TodoDueFilter` | `.all` | `.all`: any page; `.overdue`: `page.dueDate` start-of-day `< startOfToday`; `.dueThisWeek`: `page.dueDate` start-of-day `<= startOfToday + 7 days` (includes overdue, matching Home's "Due This Week"); `.hasDueDate`: `page.dueDate != nil` |
| `selectedTag` | `String?` | `nil` | When set (lowercased without `#`), matches items where `item.effectiveTags.contains(tag)` |
| `person` | `TodoPersonFilter` | `.all` | `.all`: any; `.member(UUID)`: `item.effectiveMemberIDs.contains(id)`; `.unassigned`: `item.effectiveMemberIDs.isEmpty` |
| `scope` | `TodoScopeFilter` | `.all` | `.all`: all pages; `.notesOnly`: `!page.isContact`; `.contactsOnly`: `page.isContact`; `.folder(String)`: `page.topLevelFolder?.caseInsensitiveCompare(folder) == .orderedSame`; `.page(String)`: `page.pagePath.caseInsensitiveCompare(path) == .orderedSame` |

**Computed Helpers**:
- `isActive: Bool` — true if any non-default filter is set (excluding or including `searchQuery` via separate helpers `hasFacetFilters` and `hasAnyFilter`).
- `activeFacetCount: Int` — count of non-default facet filters (`due`, `selectedTag`, `person`, `scope`) used for toolbar badge/filled-icon state and active filter pills.
- `mutating func reset()` — clears all filters back to defaults.

**Available Filter Facets** (computed once per `revisionTick` on `WorkspaceIndex` so menus never display dead options):
- `todoTags: [WorkspaceTagSummary]` — tags appearing in `effectiveTags` of ≥1 open todo, counted by open todo count, sorted by count descending then tag ascending.
- `todoFolders: [String]` — distinct non-empty, non-`crm` `topLevelFolder` values that have ≥1 open todo, sorted alphabetically.
- `todoPages: [(path: String, title: String, count: Int)]` — pages with ≥1 open todo, sorted by title A–Z.
- `todoMentionedMemberIDs: Set<UUID>` — union of all `effectiveMemberIDs` across open todos (combined with `store.roster?.choices` to populate the Person filter menu; Person filter UI hides automatically when `store.roster == nil && todoMentionedMemberIDs.isEmpty`).

---

### 4. `TodoSortOption`

Enum (`String`, `CaseIterable`, `Identifiable`) controlling page-group ordering; persisted via `UserDefaults` key `"todos-sort-order"`.

| Case | Label | SF Symbol | Page Group Comparator |
| --- | --- | --- | --- |
| `.mostRecent` *(default)* | `"Most Recent"` | `"clock"` | `lhs.updatedAt > rhs.updatedAt`, tie-break `title` A–Z, then `pagePath` |
| `.oldestFirst` | `"Oldest First"` | `"clock.arrow.circlepath"` | `lhs.updatedAt < rhs.updatedAt`, tie-break `title` A–Z, then `pagePath` |
| `.dueDate` | `"Due Date"` | `"calendar"` | Pages with `dueDate` before pages without; earliest `dueDate` first; tie-break `updatedAt` desc, then `title` A–Z |
| `.pageName` | `"Page Name"` | `"textformat.abc"` | `title` localizedCaseInsensitiveAscending, tie-break `pagePath` |
| `.mostTodos` | `"Most Todos"` | `"number"` | `lhs.items.count > rhs.items.count`, tie-break `updatedAt` desc, then `title` A–Z |

Within every `WorkspaceTodoPageGroup`, `items` remain sorted by ascending `occurrenceIndex` (Markdown document order).

---

### 5. `CompletedTodoUndo` & State Transitions

```text
[Open Todo in Markdown: "- [ ] Buy milk"]
        │
        │  User taps checkbox in TodosView
        ▼
[WorkspaceStore.setTodoChecked(item, checked: true)]
   1. Re-reads latest text(for: pagePath) & parses NoteDocument + MarkdownBlocks
   2. Locates unchecked block at exact (lineLocation + rawLineText),
      or falls back to first unchecked block matching rawLineText
   3. Runs MarkdownBlocks.toggleAndSortChecklist(in: body, atLineLocation:)
   4. Reassembles via NoteDocument.replacingBody(with:) & saves via store.edit(...)
        │
        ├── Save succeeded ──► revisionTick increments; item leaves unchecked list;
        │                      CompletedTodoUndo banner shown (~4s auto-dismiss):
        │                        { pagePath, displayText, checkedRawLine, lineLocation }
        │                              │
        │                              └── User taps "Undo" ──►
        │                                  WorkspaceStore.setTodoChecked(undo, checked: false)
        │                                  restores "- [ ] Buy milk" in source file
        │
        └── Save failed ─────► store.didFailSave(pagePath) == true;
                               inline retry banner surfaces with "Retry" action
                               and local draft stays preserved
```
