# Feature Specification: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

**Feature Branch**: `027-read-only-mode-and-locked-by`  
**Created**: 2026-12-12  
**Status**: Active  

## User Scenarios & Testing

### User Story 1 - Default Read-Only Mode with Toolbar Edit Toggle (Priority: P1)

Every existing Spiti+ page on iPhone, iPad, and Mac Catalyst opens in read-only mode (`.reading`) so household members can read, scroll, tap links, and work through checklists without accidental prose edits or unsolicited keyboards. To edit the page title, prose blocks, frontmatter properties, or embedded widgets, the user clicks the `Edit` button (`pencil`, `note-edit-toggle`) in the toolbar, which switches to `.editing` and shows `Done` to return to `.reading`.

**Independent Test**: Open any existing note on iPhone, iPad, or Mac Catalyst; verify prose and title are non-editable and the `Edit` toolbar button is visible; tap `Edit`, verify prose/title become editable and toolbar shows `Done`; tap `Done` or navigate to another note, verify the page returns to `.reading`.

**Acceptance Scenarios**:
1. **Given** an existing unlocked note on iPhone, iPad, or Mac Catalyst, **When** opened from sidebar, links, search, calendar, or todos, **Then** `interactionMode` is `.reading`, title and prose are non-editable, formatting toolbar is hidden, and the toolbar shows the `Edit` button (`note-edit-toggle`).
2. **Given** a note in `.reading` mode, **When** the user taps `Edit`, **Then** `interactionMode` switches to `.editing`, the toolbar shows `Done`, and title/prose/properties/widgets become editable.
3. **Given** a note in `.editing` mode, **When** the user taps `Done` or switches to a different note, **Then** editing dismisses cleanly and the view returns to `.reading`.
4. **Given** a brand-new draft note (unsaved, `path == nil` or unwritten `PendingSubNote`), **When** opened, **Then** it starts in `.editing` so the user can immediately type a title.

---

### User Story 2 - Locked-By Member Metadata (Priority: P1)

When a household member locks a note via `[...]` → `Lock`, Spiti+ persists `lock: true` and `locked by: <member>` in YAML frontmatter and displays `Locked by: <member>` in the note's metadata summary bar so every member knows who locked it. Unlocking writes `lock: false` and removes `locked by`.

**Independent Test**: Lock an unlocked note with a known current member; verify frontmatter contains `lock: true` and `locked by: <member>`, and the UI summary bar displays `Locked by: <member>`. Unlock the note and verify `lock: false` and `locked by` is removed.

**Acceptance Scenarios**:
1. **Given** an unlocked note and an active household member (or local display name), **When** the user taps `[...]` → `Lock`, **Then** YAML frontmatter contains `lock: true` and `locked by: <memberReference>`, `interactionMode` becomes `.locked`, `Edit` and `+` toolbar buttons are hidden, and the summary bar shows `Locked by: <member>`.
2. **Given** a locked note with `locked by: <member>`, **When** opened by any member, **Then** `Locked by: <member>` is visible in the summary bar (resolved through the household roster when available, with graceful fallback).
3. **Given** a locked note, **When** the user taps `[...]` → `Unlock`, **Then** frontmatter updates to `lock: false`, `locked by` is removed, and the page returns to `.reading` mode.

---

### User Story 3 - Modifiable Todo List Items in Read-Only Mode (Priority: P1)

Read-only mode restricts only the document/prose editor. On any unlocked page in `.reading` mode, todo list items remain fully modifiable: checking/unchecking, editing item text, adding items (via Return or the toolbar `+` button), removing items (via Backspace when empty or context menu `Delete`), reordering via drag-and-drop, indenting/outdenting, setting due dates, adding quick notes, `@mention` assignment, and toggling todos inside embedded widgets all work as normal without switching the page into `.editing` mode.

**Independent Test**: Open a note containing prose and a checklist in `.reading` mode; verify prose is not editable, then toggle a checkbox, edit a todo's text, press Return to add a new todo, tap `+` to append a todo, delete a todo via context menu or Backspace, and reorder todos — verify all changes persist to Markdown while the page stays in `.reading` mode (toolbar still shows `Edit`).

**Acceptance Scenarios**:
1. **Given** an unlocked note with prose and a checklist in `.reading` mode, **When** the user taps a todo item's text and edits it, **Then** the edit persists while the toolbar still shows `Edit` (prose remains read-only).
2. **Given** a focused todo item in `.reading` mode, **When** the user presses Return on a non-empty item, **Then** a new todo item is inserted and focused; **When** the user presses Return on an empty item in `.reading` mode, **Then** the empty item is removed and focus dismisses without creating an editable prose block.
3. **Given** an unlocked note with a checklist in `.reading` mode, **When** the user taps `+` (`Add item`), **Then** a new item is appended to the list and focused; if the appended item is in a checklist, the page stays in `.reading` mode.
4. **Given** a todo item in `.reading` mode, **When** the user deletes it (context menu `Delete` or Backspace on empty) or reorders/indents/sets due date/assigns `@mention`, **Then** the change persists cleanly.
5. **Given** a locked note (`.locked`), **When** the user interacts with any checklist item, **Then** all modifications (toggle, edit, add, delete, reorder, due date) remain blocked.

## Requirements

- **FR-001**: All existing notes on iPhone, iPad, and Mac Catalyst MUST open in `.reading` mode (`isEditing = false`).
- **FR-002**: The toolbar `Edit` / `Done` button (`note-edit-toggle`) MUST be visible on all platforms for unlocked non-draft pages.
- **FR-003**: `EditorInteractionMode` MUST cleanly separate `allowsDocumentEditing` (`.editing` only) from `allowsChecklistEditing` (`self != .locked`).
- **FR-004**: Focusing or editing a checklist item in `.reading` mode MUST NOT flip the page into `.editing` mode.
- **FR-005**: `NoteDocument.settingLocked(_:by:)` MUST write `locked by: <member>` when locking (if a member identifier/name is available) and remove `locked by` when unlocking. `NoteDocument.lockedBy` MUST read `locked by` case-insensitively and treat it as a reserved built-in field.
- **FR-006**: `InlinePropertiesSummaryBar` / `NotePropertiesView` MUST display `Locked by: <member>` when locked (resolved via `HouseholdRoster` with fallback).
- **FR-007**: All existing iOS guardrails (`check-ios-guardrails.py`), unit tests (`SpitiTests`), and UI review tests (`SpitiUIReviewTests`) MUST pass.
