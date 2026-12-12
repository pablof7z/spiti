# Implementation Plan: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

**Branch**: `027-read-only-mode-and-locked-by` | **Date**: 2026-12-12 | **Spec**: [spec.md](spec.md)

## Summary

Unify Spiti+ note pages across iPhone, iPad, and Mac Catalyst so all existing pages open in `.reading` mode with an explicit toolbar `Edit` / `Done` button, record and display `locked by: <member>` when locking a note, and keep checklist/todo items fully modifiable (toggle, edit, add, remove, reorder, indent, due date, quick note, `@mention`) in `.reading` mode without activating the prose editor.

## Technical Context

**Language/Version**: Swift 5.9+ (iOS 26.0+ / Mac Catalyst, XcodeGen `apps/ios/project.yml`)  
**Primary Dependencies**: SwiftUI, UIKit (`UITextField`, `UIToolbar`), Foundation  
**Storage**: Markdown files with YAML frontmatter via `NoteDocument` and `WorkspaceStore`  
**Testing**: XCTest (`SpitiTests`, `SpitiUIReviewTests`), `apps/ios/scripts/check-ios-guardrails.py`  
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (arm64)  
**Constraints**: All `AGENTS.md` iOS guardrails must pass; no `#available(iOS ...)`, no custom material chrome, single codec boundary (`SegmentedDocumentCodec`), single hashtag parser (`WorkspaceHashtags.spans(in:)`).

## Constitution Check

- **I. Household Control**: No new automation triggers; lock/unlock remains an explicit user action with clear attribution (`locked by: <member>`).
- **II. Privacy by Default**: `locked by` uses the same household member reference format already used by `Created by` and `Assigned to`; no external disclosure.
- **III. Clear App Ownership**: Plain-text Markdown with YAML frontmatter remains human-readable and editable (`lock: true`, `locked by: <member>`).
- **IV. Reliable and Reversible Changes**: Locking/unlocking is reversible via `[...]` → `Unlock` (which clears `locked by`). Read-only default prevents accidental edits.
- **V. Verification on Real Workflows**: Verified via unit tests (`NoteDocumentTests`, `SegmentedEditorTests`), iOS guardrails script, UI review / simulator tests, and live builds on Mac Catalyst, iPhone, and TestFlight.

## Architecture & File Changes

1. **`apps/ios/Spiti/NoteDocument.swift`**
   - Add `"locked by"` to `BuiltInField.isReserved`.
   - Add `var lockedBy: String?`.
   - Extend `func settingLocked(_ locked: Bool, by memberReference: String? = nil) throws -> String` to write `locked by` on lock and remove `locked by` on unlock.
2. **`apps/ios/Spiti/WorkspaceStore.swift`**
   - Add `var currentMemberReference: String?` resolving `roster?.currentMember?.reference(in: roster)` with fallback to `displayName`.
3. **`apps/ios/Spiti/NotePropertiesView.swift`**
   - Include `"Locked by: \(personLabel(lockedBy, roster: roster))"` in `NotePropertiesView.summaryItems` when `document.isLocked` and `document.lockedBy != nil`.
   - Show read-only `Locked by` row in `InlinePropertiesPanel` when locked and `lockedBy != nil` (for locked contacts where Properties stays visible).
4. **`apps/ios/Spiti/SegmentedNoteEditor.swift`**
   - Refine `EditorInteractionMode` (`allowsDocumentEditing`, `allowsChecklistEditing`, `allowsMetadataEditing`, `allowsWidgetEditing`).
   - Pass `allowsChecklistEditing` (and `allowsDocumentEditing`) to `SegmentedChecklistSection`.
   - Wire `onToggleWidgetTodo` to `interactionMode.allowsChecklistEditing`.
   - Allow `focusLastItemTrigger` to focus a checklist item when `interactionMode.allowsChecklistEditing` is true even if `!allowsDocumentEditing`.
   - Keep title, prose, bottom canvas tap, formatting toolbar, properties editing, icon editing, and widget configure/source gated on `allowsDocumentEditing`.
5. **`apps/ios/Spiti/SegmentedEditorSession.swift`**
   - Replace `persist(allowReading:)` with scoped `persist(scope: PersistenceScope)` (`.document` vs `.checklist`).
   - Gate checklist mutations (`toggleItem`, `updateItemTitle`, `handleChecklistReturn`, `handleChecklistBackspaceWhenEmpty`, `indentItem`, `reorderItem`, `deleteItem`, `appendNewItem`, `pruneEmptyChecklistItems`, `setDueDate`, `assignMentionedMember`, `commitMentionAssignmentIfNeeded`, `commitQuickNoteIfNeeded`, `openOrCreateItemPage`) on `interactionMode.allowsChecklistEditing`.
   - In `.reading` mode (`!allowsDocumentEditing`), handle empty-item Return and first-item Backspace cleanly by removing/dismissing instead of breaking out into or focusing prose.
   - In `moveChecklistFocus`, don't jump into prose blocks when `!allowsDocumentEditing`.
6. **`apps/ios/Spiti/SegmentedChecklistSection.swift`**
   - Accept `allowsChecklistEditing` and `allowsDocumentEditing` (replacing conflated `isEditable` / `allowsToggle`).
   - Enable `ChecklistTitleTextField`, focus card (quick note, due date, indent, `@mention`, Details), drag-and-drop reorder, and context menu (`Due Date`, `Indent/Outdent`, `Delete`) whenever `allowsChecklistEditing` is true.
   - Pass `allowsDocumentEditing` to `ChecklistTitleTextField` so its iOS keyboard accessory bar hides document-formatting buttons (`Aa`, `checklist`, `bullet`, `photo`) in `.reading` mode while keeping `Done`.
7. **`apps/ios/Spiti/WorkspaceViews.swift`**
   - Remove `requiresExplicitEditMode` and rename `isEditingOnCompact` → `isEditing`.
   - Always show `Edit` / `Done` (`note-edit-toggle`) when `!isLocked && !isDraft` on all platforms.
   - Reset `isEditing = false` on `activePath` change, `isLocked == true`, `onDisappear`, and `onDismissKeyboard` (only when `isEditing` was true, not when dismissing a checklist keyboard in `.reading`).
   - Remove `if focused ... { isEditing = true }` from `onFocusChange` so focusing a checklist item in `.reading` mode keeps the page in `.reading`.
   - Update lock toggle action to call `settingLocked(nextLocked, by: nextLocked ? store.currentMemberReference : nil)`.
   - Update `addItemToLastList()` so appending to a checklist does not force `isEditing = true`; only enter `.editing` if the appended item lands in prose (e.g. a bullet list).
8. **Docs & Tests**
   - Update `apps/ios/DESIGN.md` Editor section to reflect universal read-only default, `locked by: <member>`, and read-only checklist editing.
   - Add unit tests in `apps/ios/SpitiTests/NoteDocumentTests.swift` and `apps/ios/SpitiTests/SegmentedEditorTests.swift`.
   - Update any affected UI tests in `apps/ios/SpitiUIReviewTests/` if they assumed non-iPhone starts in edit mode or check lock behavior.

## Throughput Checkpoint (Poteto Mode)

- **Blocking first steps**: `EditorInteractionMode` + `NoteDocument` lock metadata API must land before view/session/test consumers compile against them.
- **Independent workstreams**: `NoteDocument` + `NotePropertiesView` + `WorkspaceStore` (locked-by metadata) is disjoint from `SegmentedEditorSession` + `SegmentedChecklistSection` + `SegmentedNoteEditor` (read-only todo editing), though `WorkspaceViews.swift` wires both together.
- **Shared mutable state**: Single iOS target (`apps/ios/Spiti/`), `WorkspaceViews.swift` touches both features — keep in one cohesive implementation owner to avoid merge conflicts.
- **Smallest safe decomposition**: One implementation subagent owns the tightly coupled Swift files + unit tests, then main agent reviews diff, runs guardrails + unit tests + simulator UI verification, commits, pushes, and deploys.
