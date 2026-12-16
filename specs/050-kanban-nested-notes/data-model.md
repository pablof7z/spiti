# Data Model: Kanban Nested Child Notes

## Entities

### `KanbanChildNotesMode` (new enum in `SavedViewModels.swift`)

- Raw values (`String`, `Codable`, `CaseIterable`, `Identifiable`, `Hashable`, `Sendable`):
  - `separate`: Every matching note renders as an independent card (default when omitted in serialized configs).
  - `grouped`: Direct matching children (depth 1 in the matched on-board hierarchy) attach as compact rows under their nearest matching ancestor card; depth 2+ descendants are hidden.
  - `hidden`: All matching descendants with a matching on-board ancestor are omitted.

### `KanbanBoardConfig` (extended in `SavedViewModels.swift`)

- Existing fields:
  - `columns: [KanbanColumn]`
- New field:
  - `childNotes: KanbanChildNotesMode` (default `.separate`).
- Coding rules:
  - Decode `childNotes` via `decodeIfPresent`; default to `.separate` when missing.
  - Custom `Decodable` on `KanbanChildNotesMode`: in canonical strict decoding (`decoder.requiresCanonicalSavedQuery`), reject unknown string values with `SavedQueryError.invalid`; otherwise fall back leniently to `.separate` so `SavedViewDocument.parse` and `NoteDocument.parseAttachedViewEntry` never discard the view on unknown values.
  - Encode `childNotes` when non-default (`.grouped` or `.hidden`) so YAML/JSON stays compact and backwards-compatible.

### `KanbanColumn` (extended in `SavedViewModels.swift`)

- Existing fields: `id`, `title`, `color`, `startsFolded`, `isFallback`, `rules`
- New field:
  - `childPropertyKey: String?` (optional, default `nil`).
- Validation / normalization:
  - `trimmedChildPropertyKey: String?`: trimmed string, or `nil` if empty/whitespace-only. Normalized in `KanbanColumn.init`, `KanbanColumn.init(from:)`, and `KanbanColumnsEditorSheet` Save so in-memory and persisted configs stay equal.
  - Allowed on both explicit columns and fallback columns (not cleared when `isFallback == true`).
  - Encoded via `encodeIfPresent` only when non-empty.

### `KanbanChildCardItem` (new struct in `SavedViewEvaluator.swift`)

- `entry: WorkspaceEntrySummary`
- `propertyValue: String?` (formatted value of the parent column's `childPropertyKey`, or `nil` if unset/empty)
- `id: String` (`entry.id`)

### `KanbanCardItem` (new struct in `SavedViewEvaluator.swift`)

- `entry: WorkspaceEntrySummary`
- `children: [KanbanChildCardItem]` (always empty in `.separate` and `.hidden`; depth-1 direct matched children in `.grouped`, preserving `view.sort` order)
- `id: String` (`entry.id`)

### `KanbanColumnBucket` (updated in `SavedViewEvaluator.swift`)

- `cards: [KanbanCardItem]` (primary storage for bucket cards)
- `entries: [WorkspaceEntrySummary]` (computed convenience `cards.map(\.entry)` for existing callers/tests)
- Convenience `init(..., entries: [WorkspaceEntrySummary])` preserved so existing callers compile unchanged.
- `totalVisibleCount` on `KanbanBoardResult` equals sum of `bucket.cards.count` across all buckets.
- `SavedViewEvaluationResult.matchingNotePaths` includes both visible parent card paths and attached child paths (lowercased) so unread badges still detect changes on attached child notes.
