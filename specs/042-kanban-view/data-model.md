# Data Model: Fizzy-Style Kanban View (`042-kanban-view`)

## Core Entities

### 1. `SavedViewPresentation` (extended)
Existing enum in `apps/ios/Spiti/SavedViewModels.swift`:
- `notes`
- `todos`
- `calendar`
- `contacts`
- **`kanban`** *(new)* — label `"Kanban"`, default SF Symbol `"rectangle.split.3x1"`.

### 2. `SavedView` (extended)
Existing `Codable` struct persisted in `.settings.json` (household-shared, keyed by view ID) and `personal-views.json` (personal):
- Added optional property: `var kanbanConfig: KanbanBoardConfig? = nil`
- Effective accessor: `var effectiveKanbanConfig: KanbanBoardConfig` returns `kanbanConfig ?? .fizzyDefaults`.
- Backward compatibility: `decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)` so existing saved views decode cleanly without migration.

### 3. `KanbanBoardConfig`
`struct KanbanBoardConfig: Codable, Equatable, Hashable, Sendable`
- `var columns: [KanbanColumn]` — ordered left-to-right; order defines **first-match-wins** precedence.
- `var showMaybeColumn: Bool` — toggles the read-only **Maybe?** catch-all column for board notes matching no explicit column (default: `true`).
- `static var fizzyDefaults: KanbanBoardConfig`:
  - `Not Now` (`id: "not-now"`, color: `.slate`, `startsFolded: true`, rules: `[status = "not-now"]`)
  - `Done` (`id: "done"`, color: `.green`, `startsFolded: true`, rules: `[status = "done"]`)
  - `showMaybeColumn: true` (rendered between `Not Now` and active/custom columns, or as the expanded default landing column alongside folded `Not Now` and `Done`).

### 4. `KanbanColumn`
`struct KanbanColumn: Codable, Equatable, Hashable, Identifiable, Sendable`
- `var id: String` (UUID or stable default slug like `"not-now"`, `"done"`)
- `var title: String` (non-empty trimmed display name)
- `var color: KanbanColumnColor` (curated semantic palette enum: `.blue`, `.indigo`, `.purple`, `.pink`, `.red`, `.orange`, `.yellow`, `.green`, `.teal`, `.slate` — all adaptive for Light/Dark modes)
- `var startsFolded: Bool` (whether the column starts folded as a vertical strip on Mac/iPad or collapsed on iPhone)
- `var rules: [KanbanPropertyRule]` (validation: MUST contain at least 1 rule with a non-empty key for explicit columns)

### 5. `KanbanPropertyRule`
`struct KanbanPropertyRule: Codable, Equatable, Hashable, Identifiable, Sendable`
- `var id: String`
- `var key: String` (frontmatter property name, e.g., `"status"`, `"assigned_to"`, `"priority"`)
- `var target: KanbanRuleTarget`

### 6. `KanbanRuleTarget`
`enum KanbanRuleTarget: Codable, Equatable, Hashable, Sendable`
- `case value(String)` — matches when the note's property equals the trimmed value (case-insensitive); on move, sets `key: <value>`.
- `case empty` — matches when the note's property is absent or blank; on move, removes `key` from frontmatter.
- `case currentUser` — valid for assignee keys (`assigned_to` / `Assigned to`); matches when the note is assigned to the active viewer's household identity (`currentMemberID`); on move, writes the active viewer's household name/reference to `key`.

### 7. `KanbanBoardEvaluation` (transient evaluation model)
Produced by `SavedViewEvaluator` when `view.viewAs == .kanban`:
- `struct KanbanColumnBucket: Equatable, Identifiable`:
  - `let id: String` (column ID or `"__maybe__"`)
  - `let column: KanbanColumn?` (`nil` for the built-in `Maybe?` catch-all)
  - `let title: String`
  - `let color: KanbanColumnColor`
  - `let isCatchAll: Bool` (`true` for `Maybe?`, `false` for explicit columns)
  - `let startsFolded: Bool`
  - `let entries: [WorkspaceEntrySummary]` (already sorted by `SavedView.sort`)
- `struct KanbanBoardResult: Equatable`:
  - `let buckets: [KanbanColumnBucket]`
  - `let totalVisibleCount: Int` (sum of cards across visible buckets; feeds sidebar `matchingCount`)

## State Transitions & Validation Rules

1. **Placement**:
   - Evaluate board filter + inline search → candidate `[WorkspaceEntrySummary]` sorted by `view.sort`.
   - For each candidate note, test `config.columns` in order `0 ..< count`.
   - First column where *every* rule in `column.rules` matches receives the note.
   - If no explicit column matches and `config.showMaybeColumn == true`, the note is placed in the `Maybe?` catch-all bucket.
   - If `config.showMaybeColumn == false`, unmatched notes are excluded from visible board buckets (and untouched on disk).
2. **Card Move (`applyKanbanMove`)**:
   - Reject if `targetColumn` is `Maybe?` (`isCatchAll == true`) → no-op.
   - Reject if target note `NoteDocument(text).isLocked == true` → return `.blockedLocked(lockedBy:)`.
   - Apply each rule in `targetColumn.rules` in order:
     - `.value(v)` → set frontmatter `key` to `v` (preserving existing case-insensitive key name if present, else writing `rule.key`).
     - `.empty` → remove frontmatter `key` (case-insensitive match).
     - `.currentUser` → resolve current member display name/ref; if unavailable, return `.missingCurrentUser`, else set frontmatter `key` to that value.
   - Save updated Markdown note via `WorkspaceStore` (triggers live index refresh + peer sync).
   - Re-evaluate placement: if resulting bucket ID != `targetColumn.id`, return `.movedButMatchedEarlierColumn(actualColumnTitle:)`; otherwise return `.moved`.
3. **Column Editor Validation**:
   - Explicit column title must be non-empty after trimming.
   - Explicit column must have at least 1 rule, and every rule must have a non-empty trimmed key (and non-empty value if `.value`).
