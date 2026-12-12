# Tasks: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

**Input**: Design documents from `/specs/027-read-only-mode-and-locked-by/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `quickstart.md`

## Phase 1: Foundational Domain Model

**Purpose**: Establish the domain model types before wiring views and tests.

- [X] T001 Refine `EditorInteractionMode` (`allowsDocumentEditing`, `allowsChecklistEditing`, `allowsMetadataEditing`, `allowsWidgetEditing`) per `data-model.md` (`EditorInteractionMode`) in `apps/ios/Spiti/SegmentedNoteEditor.swift`
- [X] T002 [P] Add `NoteDocument.lockedBy`, reserve `"locked by"` in `BuiltInField.isReserved`, and extend `NoteDocument.settingLocked(_:by:)` per `data-model.md` (`NoteDocument.isLocked`, `NoteDocument.lockedBy`) in `apps/ios/Spiti/NoteDocument.swift`
- [X] T003 [P] Add `WorkspaceStore.currentMemberReference` per `data-model.md` (`WorkspaceStore.currentMemberReference`) in `apps/ios/Spiti/WorkspaceStore.swift`

---

## Phase 2: User Story 1 - Default Read-Only Mode with Toolbar Edit Toggle (Priority: P1)

**Goal**: Open all existing pages in `.reading` mode on iPhone, iPad, and Mac Catalyst with a toolbar `Edit`/`Done` toggle.

**Independent Test**: Open any existing note; confirm `.reading` mode and `note-edit-toggle` visibility; toggle `Edit`/`Done` and confirm state resets when switching pages or disappearing.

- [X] T004 [US1] Replace `requiresExplicitEditMode` and `isEditingOnCompact` with universal `isEditing` defaulting to read-only for existing pages, show `note-edit-toggle` on all platforms, and reset `isEditing` on `activePath` change / `isLocked` / `onDisappear` in `apps/ios/Spiti/WorkspaceViews.swift`

---

## Phase 3: User Story 2 - Locked-By Member Metadata (Priority: P1)

**Goal**: Record `locked by: <member>` on lock, remove it on unlock, and display `Locked by: <member>` on locked notes.

**Independent Test**: Lock a note with an active member and verify frontmatter + summary bar show `Locked by: <member>`; unlock and verify `locked by` is removed.

- [X] T005 [US2] Pass `by: nextLocked ? store.currentMemberReference : nil` when toggling lock in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T006 [P] [US2] Display `Locked by: <member>` in `NotePropertiesView.summaryItems` (for `InlinePropertiesSummaryBar`) and read-only `InlinePropertiesPanel` when locked per `data-model.md` (`NoteDocument.lockedBy`) in `apps/ios/Spiti/NotePropertiesView.swift`
- [X] T007 [P] [US2] Add unit tests for `lockedBy`, `settingLocked(_:by:)`, unlock cleanup, and `NotePropertiesView.summaryItems` in `apps/ios/SpitiTests/NoteDocumentTests.swift`

---

## Phase 4: User Story 3 - Modifiable Todo List Items in Read-Only Mode (Priority: P1)

**Goal**: Allow full todo/checklist manipulation (toggle, edit text, add, delete, reorder, indent, due date, quick note, `@mention`, widget todo toggle) in `.reading` mode without entering `.editing`.

**Independent Test**: In `.reading` mode, verify prose/title edits are blocked while checklist toggle, title edit, Return add, `+` add, Backspace/context-menu delete, reorder, and indent all persist and keep the page in `.reading` mode.

- [X] T008 [US3] Introduce `SegmentedEditorSession.PersistenceScope` (`.document` vs `.checklist`) per `data-model.md` (`SegmentedEditorSession.PersistenceScope`) and gate all checklist mutations on `interactionMode.allowsChecklistEditing`, handling empty-item Return, first-item Backspace, and arrow navigation cleanly when `!allowsDocumentEditing` in `apps/ios/Spiti/SegmentedEditorSession.swift`
- [X] T009 [US3] Update `SegmentedChecklistSection` and `ChecklistTitleTextField` to use `allowsChecklistEditing` for editing, focus card, drag-reorder, and context-menu actions, and `allowsDocumentEditing` to keep the iOS keyboard accessory bar clean in `.reading` mode in `apps/ios/Spiti/SegmentedChecklistSection.swift`
- [X] T010 [US3] Wire `SegmentedNoteEditor` to pass `allowsChecklistEditing` and `allowsDocumentEditing` to `SegmentedChecklistSection`, enable `onToggleWidgetTodo` via `allowsChecklistEditing`, and allow `focusLastItemTrigger` to focus checklist items in `.reading` mode in `apps/ios/Spiti/SegmentedNoteEditor.swift`
- [X] T011 [US3] Update `WorkspaceViews.swift` so `onFocusChange` does not flip `isEditing = true` when focusing a checklist item in `.reading` mode, `onDismissKeyboard` only resets `isEditing` when `isEditing` is true, and `addItemToLastList()` keeps `.reading` mode when appending to a checklist in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T012 [US3] Add unit tests covering `.reading` vs `.editing` vs `.locked` behavior in `SegmentedEditorSession` (prose blocked in `.reading`, checklist toggle/edit/add/delete/reorder/indent allowed in `.reading`, all blocked in `.locked`) in `apps/ios/SpitiTests/SegmentedEditorTests.swift`

---

## Phase 5: Polish & Verification

- [X] T013 [P] Update `apps/ios/DESIGN.md` Editor section to document universal read-only default, `locked by: <member>`, and read-only checklist editing
- [X] T014 Review and update any affected UI tests in `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` (if needed for universal edit mode or locked-by assertions)
- [X] T015 Run `python3 apps/ios/scripts/check-ios-guardrails.py`, `SpitiTests`, and simulator verification per `quickstart.md`
