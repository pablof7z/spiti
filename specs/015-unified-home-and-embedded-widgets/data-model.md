# Data Model: Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links

**Feature**: `015-unified-home-and-embedded-widgets`  
**Date**: 2026-12-07

## Entities

### 1. `EmbeddedWidgetKind`
Supported fenced-block widget types (case-insensitive fence info string):
- `pinned` — workspace entries where `isPinned == true`, sorted alphabetically by title (tie-broken by path).
- `recent` — workspace entries sorted by `updatedAt` descending (tie-broken by path), excluding the hosting page by default and excluding `/crm/` contacts unless `includeContacts: true`.
- `due` — workspace entries with YAML frontmatter `due: YYYY-MM-DD` overdue or within `days` days (default `7`), sorted earliest due date first.

### 2. `EmbeddedWidgetConfig`
Parsed from optional `key: value` lines inside the fenced block body:
- `limit: Int?` — positive integer cap (`>= 1`); invalid or non-positive values ignored. Defaults: `nil` (all) for `pinned`, `10` for `recent`, `10` for `due`.
- `pathPattern: String?` — optional `path:` filter (regex or prefix, leading `/` normalized against workspace-relative paths).
- `excludePinned: Bool?` — optional `excludePinned:` override (`true`/`false`/`yes`/`no`). Default for `recent`: `true` when the same document also contains a `pinned` widget, `false` otherwise.
- `includeContacts: Bool?` — optional `includeContacts:` override. Default: `false` for `recent`, `true` for `pinned` and `due`.
- `days: Int?` — positive integer horizon (`>= 0`) for `due` widgets; default `7`.
- `hasInvalidPattern: Bool` — `true` when `pathPattern` was not valid regex syntax and fell back to plain prefix matching.

### 3. `EmbeddedWidgetBlock`
A parsed fenced widget block within a document body:
- `id: String` — deterministic identity combining `kind.rawValue` and `fullRange.location`.
- `kind: EmbeddedWidgetKind` — widget type.
- `fullRange: NSRange` — UTF-16 range of the entire fenced block in the note body (opening fence through closing fence).
- `lineRange: NSRange` — full line range including trailing newline if present.
- `config: EmbeddedWidgetConfig` — parsed configuration.
- `rawBody: String` — inner configuration text between fences.

Validation rules:
- Only closed fenced blocks (` ``` ` or `~~~`, matching character and `>=` length on closing line) are parsed as widgets; unclosed fences remain plain text.
- Opening fence info string must contain only the widget keyword (case-insensitive, trimmed whitespace).

### 4. `TodoPropertyFilter`
A YAML frontmatter property filter applied to source pages in Todos:
- `key: String` — display/original property key (trimmed, non-empty).
- `normalizedKey: String` — canonical lowercase trimmed key.
- `value: String` — expected property value (trimmed, non-empty; matched case-insensitively).

### 5. `TodoPathPatternFilter`
A workspace path filter for Todos links and embedded widgets:
- `rawPattern: String` — original pattern string (e.g., `^/projects/project1`).
- `normalizedPattern: String` — leading `^/` normalized to `^/?` (or leading `/` stripped for prefix matching) so both `/projects/project1` and `projects/project1` match workspace-relative paths like `projects/project1.md` and `projects/project1/sub.md`.
- `usesFallbackPrefix: Bool` — `true` if regex compilation failed and plain case-insensitive prefix matching is used.

### 6. `TodoViewLaunch` (parsed from `[[todo:<query>|<label>]]`)
Payload carried when navigating from a special Todos link into `TodosView`:
- `title: String?` — optional custom navigation title from `|Label` (nil → `"Todos"`).
- `initialFilter: TodoFilterState` — pre-populated filter state combining standard facets (`searchQuery`, `due`, `selectedTag`, `person`, `scope`) plus `pathPattern: TodoPathPatternFilter?` and `propertyFilters: [TodoPropertyFilter]`.
- `initialSort: TodoSortOption?` — optional sort override from `sort=` parameter (`nil` uses persisted user preference).
- `pendingPersonQuery: String?` — optional raw `person=` value (`me`/`mine`/name) resolved against `store.roster` at view launch time.

### 7. `TodoLinkSpan`
Inline occurrence of `[[todo:...]]` within a note body:
- `fullRange: NSRange` — UTF-16 range of `[[todo:...]]`.
- `labelRange: NSRange?` — UTF-16 range of explicit `Label` after `|`, or `nil` for bare `[[todo:]]`.
- `displayLabel: String` — explicit label or `"Todos"` when omitted.
- `rawQuery: String` — raw parameter string between `todo:` and `|` / `]]`.
- `launch: TodoViewLaunch` — parsed launch payload.
- `lineLocation: Int` — UTF-16 start offset of the containing line.

### 8. Extensions to Existing Models
- `WorkspaceTodoPageGroup` (`TodosModel.swift`): adds `frontmatterProperties: [String: String]` (normalized lowercase key → trimmed value from `NoteDocument.customProperties` plus built-in scalar fields like `due`) so `TodoPropertyFilter` evaluates in O(1) without re-parsing Markdown during filtering.
- `TodoFilterState` (`TodosModel.swift`): adds `pathPattern: TodoPathPatternFilter?` and `propertyFilters: [TodoPropertyFilter]` (included in `activeFacetCount`, `hasFacetFilters`, and `reset()`).
- `WorkspaceTab` (`WorkspaceViews.swift`): reduced to `.home` and `.contacts`.
- `WorkspaceDestination` (`WorkspaceViews.swift`): adds `.todos(TodoViewLaunch)`.
- `WorkspaceSidebarSelection` (`WorkspaceSplitView.swift`): removes `.notesRoot` (`.home` now owns `/README.md`), keeps `.home`, `.contacts`, `.note(path:)`, `.newDraft(directory:)`.
