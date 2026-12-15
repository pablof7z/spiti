# Phase 0 Research: Fizzy-Style Kanban View (`042-kanban-view`)

## Technical Decisions

### 1. Integrating `Kanban` into `SavedViewPresentation`
- **Decision**: Add `case kanban` to `SavedViewPresentation` in `apps/ios/Spiti/SavedViewModels.swift` (alongside `.notes`, `.todos`, `.calendar`, `.contacts`), with `label = "Kanban"` and `defaultIcon = "rectangle.split.3x1"`.
- **Rationale**: `SavedViewFilterEditor.swift` iterates `SavedViewPresentation.allCases` to populate the **View as** submenu, and `SavedViewDetailView.swift` + `SavedViewEvaluator.swift` switch exhaustively on `view.viewAs`. Adding `.kanban` makes Kanban a first-class view presentation with zero special-case navigation wiring.
- **Alternatives considered**: Adding `.kanban` as a third case of `NotesViewLayout` (rejected by user — Kanban has its own column rules and `Maybe?` toggle that belong to a dedicated `View as:` presentation).

### 2. Forward-Compatible Storage in `.settings.json` and `personal-views.json`
- **Decision**: Add an optional `kanbanConfig: KanbanBoardConfig?` field to `SavedView` (encoded only when non-nil or when `viewAs == .kanban`, decoded via `decodeIfPresent` defaulting to `KanbanBoardConfig.fizzyDefaults` when `viewAs == .kanban`).
- **Rationale**: Existing household views in `.settings.json` (per-view CRDT map) and `personal-views.json` decode cleanly without migration. Older views without `kanbanConfig` automatically receive Fizzy starter defaults (`Not Now` folded, `Maybe?` enabled, `Done` folded) when switched to `View as: Kanban`.
- **Alternatives considered**: Storing Kanban columns in a separate settings file (rejected — splits view ownership and breaks atomic per-view CRDT merge in `.settings.json`).

### 3. Frontmatter Property Matching & Assignee Key Normalization
- **Decision**: Match column rules against `WorkspaceEntrySummary.frontmatterProperties` case-insensitively on keys (normalizing `assigned_to` and `Assigned to` as equivalent assignee keys), and evaluate `valueKind`:
  - `.value(String)`: trimmed case-insensitive match against the property value.
  - `.empty`: matches when the property is absent or whitespace-only.
  - `.currentUser`: matches when the note's resolved assignee (`effectiveMemberIDs` or matching frontmatter assignee value) contains `currentMemberID`.
- **Rationale**: Spiti+ notes already use `Assigned to` (built-in property) as well as custom snake_case keys like `assigned_to` or `status`. Case-insensitive key lookup + assignee alias handling ensures boards work seamlessly whether a note was edited in Spiti+'s Properties UI or a plain-text Markdown editor.
- **Alternatives considered**: Strict case-sensitive key matching (rejected — breaks when a user writes `Assigned to:` in Spiti+ UI and `assigned_to:` in a column rule).

### 4. Non-Destructive Frontmatter Write-Back on Card Move
- **Decision**: Add a single `WorkspaceStore.applyKanbanMove(path:to:memberRoster:currentMemberID:)` method that loads the note via `NoteDocument(text)`, checks `!doc.isLocked` (throwing a typed `.noteLocked(lockedBy:)` error if locked), and sequentially applies **only** the target column's explicit rules using `NoteDocument`'s existing property mutation methods (`changingProperty` / `removingProperty` / `settingProperty`), preserving the note body and all unmentioned frontmatter keys, then writes atomically through the existing save path.
- **Rationale**: Reuses Spiti+'s tested YAML frontmatter parser/serializer (`NoteDocument`), guarantees Constitution Principle III (plain readable Markdown) and Principle IV (reversible, non-destructive writes), and automatically triggers live index refresh and peer sync.
- **Alternatives considered**: Direct regex/string manipulation of YAML headers (rejected — fragile and duplicates `NoteDocument` codec).

### 5. Native UI Architecture for Regular (Mac/iPad) vs. Compact (iPhone)
- **Decision**:
  - **Regular width (Mac / iPad)**: `ScrollView(.horizontal)` hosting Fizzy-style columns. Each **expanded column** renders its cards inside a real `SwiftUI.List` (`.listStyle(.plain)`, `.scrollContentBackground(.hidden)`) with `.draggable(entry.path)` on cards, `.contextMenu` ("Move to…"), and `.dropDestination(for: String.self)` on the column. Each **folded column** renders as a narrow vertical `Button` strip (accent tint, rotated title, count badge) that expands on tap and also accepts `.dropDestination(for: String.self)`.
  - **Compact width (iPhone)**: Real `SwiftUI.List` (`.listStyle(.insetGrouped)`) using native collapsible `Section(isExpanded:)` per column (color-accented header with title and count badge, native system disclosure chevron, full-width cards, `.contextMenu` + accessible "Move to…" menu).
  - **Column Editor**: Native `.sheet` with `NavigationStack` and `SwiftUI.Form` / `SwiftUI.List` (`.onMove`, `.onDelete`, `Toggle`, `Picker`, `TextField`).
  - **View Options Menu**: Reuses existing native `.toolbar` `Menu` (`SavedViewDisplayMenu`).
- **Rationale**: Every list, disclosure section, sheet, toolbar menu, and drag/drop target uses authentic Apple platform controls (iOS 26 / macOS 26), avoiding hand-rolled mimics and satisfying `check-ios-guardrails.py` and `native-ui-audit`.
- **Alternatives considered**: Custom `VStack`/`ForEach`/`Divider` card stacks with custom disclosure chevrons (rejected — violates native UI audit rules and loses native accessibility/selection/scroll behavior).

### 6. First-Match-Wins Overlap Notice
- **Decision**: After `applyKanbanMove` writes the target column's rules and re-evaluates the board, compare the card's resulting column ID with the requested target column ID. If the card landed in an earlier (left-hand) column due to first-match-wins, surface a concise, dismissible notice in the view explaining that the note's properties were updated but it still matches the earlier column.
- **Rationale**: Satisfies FR-011 without silently deleting unrelated frontmatter or leaving the user wondering why their drag snapped back.
- **Alternatives considered**: Automatically stripping properties from the source column on move (explicitly rejected by user — only target column rules should be applied).
