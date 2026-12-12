# Research: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

## Decisions

### 1. Unified Read-Only Default Across All Platforms
- **Decision**: Replace the platform-gated `requiresExplicitEditMode` + `isEditingOnCompact` in `WorkspaceViews.swift` with a universal `@State private var isEditing: Bool` initialized to `autoFocus || isUnwrittenSubNote || path == nil`, and reset to `false` on `activePath` change, `isLocked == true`, and `onDisappear`.
- **Rationale**: Previously only compact iPhone defaulted to `.reading` (`requiresExplicitEditMode`), while Mac Catalyst and iPad opened directly in `.editing`. Unifying removes a platform-conditional branch and delivers consistent read-only-first behavior everywhere.
- **Alternatives considered**: Keeping `requiresExplicitEditMode` as `true` everywhere (rejected: dead boolean and misleading `isEditingOnCompact` naming).

### 2. Domain Model Split in `EditorInteractionMode`
- **Decision**: Model capabilities directly on `EditorInteractionMode`:
  - `allowsDocumentEditing: Bool { self == .editing }` (title, prose, bottom canvas tap, formatting toolbar, widget config/source)
  - `allowsChecklistEditing: Bool { self != .locked }` (toggle, edit title, add via Return / `+`, delete via context menu / Backspace, reorder, indent, due date, quick note, `@mention`, widget todo toggle)
  - `allowsMetadataEditing: Bool { self == .editing }` (inline properties panel editing, page icon)
  Keep `allowsChecklistToggle` as an alias for `allowsChecklistEditing` if needed, or migrate all callers in one wave.
- **Rationale**: Eliminates scattered `isEditable` vs `allowsToggle` conditionals across `SegmentedNoteEditor`, `SegmentedEditorSession`, and `SegmentedChecklistSection`. Every mutation in `SegmentedEditorSession` explicitly declares whether it requires `.document` or `.checklist` permission via `persist(scope:)`.
- **Alternatives considered**: Adding a second boolean `isChecklistEditable` in views (rejected: duplicates state that belongs in `EditorInteractionMode`).

### 3. `locked by` Frontmatter Representation and Display
- **Decision**: Add `lockedBy` property on `NoteDocument` (case-insensitive match on `"locked by"`, reserved in `BuiltInField.isReserved`) and extend `settingLocked(_ locked: Bool, by memberReference: String? = nil) throws -> String`. When `locked == true` and `memberReference` is non-empty, write `locked by: <ref>`; when `locked == false`, write `lock: false` and remove `locked by`. Resolve `memberReference` from `WorkspaceStore.currentMemberReference` (roster `currentMember.reference(in: roster)`, falling back to `displayName`). Display `Locked by: <label>` in `NotePropertiesView.summaryItems` (shown in `InlinePropertiesSummaryBar`, which is rendered even when locked and Properties collapsed) and as a read-only row in `InlinePropertiesPanel` (for locked contacts).
- **Rationale**: Reuses the exact `HouseholdRoster` reference & `personLabel` resolution already used by `Created by` and `Assigned to`, works offline/local via `displayName` fallback, and preserves full Markdown readability per Constitution Principle III.
- **Alternatives considered**: Storing `locked_by` with underscore (rejected: user explicitly requested `"locked by: <member>"`, matching `"Created by"` / `"Assigned to"` space-separated convention).

### 4. Toolbar `+` (`Add item`) and Keyboard Accessory Behavior in `.reading` Mode
- **Decision**:
  - In `addItemToLastList()`: inspect whether the appended item belongs to a checklist (last list is `.checklist`) vs prose/bullet list. If it appends to a checklist, keep `isEditing = false` (stay in `.reading`) and let `SegmentedNoteEditor`'s `focusLastItemTrigger` focus the new checklist item when `interactionMode.allowsChecklistEditing` is true. Only flip `isEditing = true` if the appended item is in a prose/bullet block that requires document editing.
  - In `ChecklistTitleTextField` (iOS keyboard accessory toolbar): when `!allowsDocumentEditing`, omit document-formatting actions (`Aa`, `checklist`, `bullet`, `photo`) and keep `Done` so dismissing the checklist keyboard feels native without exposing disabled/inert document actions.
  - In `SegmentedEditorSession.handleChecklistReturn` and `handleChecklistBackspaceWhenEmpty`: when `!interactionMode.allowsDocumentEditing`, pressing Return on an empty checklist item removes the empty item and dismisses focus instead of calling `breakOutOfChecklistIntoProse()`; backspacing the first empty checklist item dismisses focus instead of focusing a read-only prose block.
- **Rationale**: Prevents `.reading` mode from leaking into uneditable prose states when adding or deleting todo items.
