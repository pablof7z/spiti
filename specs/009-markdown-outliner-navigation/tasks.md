---

description: "Actionable task list for Spec 009 Markdown Outliner & Workflowy-Style Child Expansion"
---

# Tasks: Markdown Outliner & Workflowy-Style Child Expansion

**Input**: Design documents from `/specs/009-markdown-outliner-navigation/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/outliner-ui.md, quickstart.md

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: User story label (`[US1]`–`[US5]`)

## Phase 1: Setup

- [X] T001 Confirm `apps/ios/project.yml` source globs pick up new Swift files cleanly and regenerate `apps/ios/HouseholdNotes.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml` after adding `OutlineProjection.swift` and `OutlineProjectionTests.swift`

---

## Phase 2: Foundational (Core Markdown Subtree, Projection & Per-Device State)

- [X] T002 [P] Extend `apps/ios/HouseholdNotes/MarkdownBlocks.swift` with `indentBlock(outdent:in:blockIndex:)`, `subtreeRange(at:in:)`, `moveSubtree(from:to:in:)`, `moveSubtreeByStep(at:delta:in:)`, and `reconcileLinks(in:sourcePath:missingTargets:)` per `data-model.md` (`MarkdownBlock` subtree and reconciliation transforms)
- [X] T003 [P] Create `apps/ios/HouseholdNotes/OutlineProjection.swift` implementing `OutlineNode` (per `data-model.md` `OutlineNode.id`, `OutlineNode.ownerPath`, `OutlineNode.blockIndex`, `OutlineNode.block`, `OutlineNode.visualDepth`, `OutlineNode.resolvedLinkPath`, `OutlineNode.isExpanded`, `OutlineNode.isCycle`, `OutlineNode.isVirtualEmptyChild`, `OutlineNode.isPlaceholderTitle`), recursive `OutlineProjection.build(...)` with ancestor cycle guard and matching leading heading suppression, and `ExpansionStateStore` (per `data-model.md` `ExpansionStateStore.storageKey`, `ExpansionStateStore.entries`) backed by `UserDefaults`
- [X] T004 [P] Clean up `apps/ios/HouseholdNotes/MarkdownEditorControls.swift` by removing unused Spec 005 classes (`MarkdownTextView`, `MarkdownPresentation`, `MarkdownGutter`) and adding `Indent`, `Outdent`, and `Create linked note` actions to `MarkdownKeyboard`

---

## Phase 3: User Story 1 - Borderless Markdown Document Surface (Priority: P1) 🎯 MVP

**Goal**: Remove native list-cell chrome, separators, and swipe actions so notes render and edit as clean, borderless Markdown with plain nested bullets staying inside the current file.
**Independent Test**: Open a mixed Markdown note with headings, prose, 2-level nested bullets, and checklists; edit prose, indent/outdent bullets, toggle checkboxes, and verify zero list separators or swipe actions exist and Markdown saves cleanly.

- [X] T005 [US1] Rebuild `apps/ios/HouseholdNotes/BlockNoteEditor.swift` using a plain vertical self-sizing compositional layout (no `UICollectionLayoutListConfiguration`, zero separators, zero list-cell backgrounds, zero swipe actions, zero `UnlinkedEntryCell`) rendering `OutlineNode` cells with natural Markdown spacing, indent/outdent keyboard commands, and optical bullet/checkbox markers
- [X] T006 [US1] Wire `ExpansionStateStore` from `apps/ios/HouseholdNotes/HouseholdNotesApp.swift` into `apps/ios/HouseholdNotes/WorkspaceViews.swift` and update `WorkspaceDocumentScreen` to pass multi-file read/write callbacks, remove `unlinkedEntries` appendix props, and remove the root toolbar New note and Search buttons

---

## Phase 4: User Story 2 - Explicit Non-Swipe Linked Note Creation & Navigation (Priority: P1)

**Goal**: Promote any unlinked bullet/checklist into a linked child note via keyboard bar or context menu (with lazy file creation), open linked notes by tapping the link, toggle linked checkboxes independently, and rename link labels without navigating.
**Independent Test**: Promote `* project1` via non-swipe action, back out empty (verify zero orphan file/link), promote again and enter content (verify `project1.md` and link), tap link to push into `project1.md`, and edit label via context menu.

- [X] T007 [US2] Implement non-swipe linked-note promotion (`Create linked note` on `MarkdownKeyboard` and `UIContextMenuConfiguration` with **Create linked note**, **Expand as linked note**, **Open note**, **Edit label**), tap-to-zoom link handling, independent linked checkbox toggling, and VoiceOver custom actions in `apps/ios/HouseholdNotes/BlockNoteEditor.swift`
- [X] T008 [US2] Support inline lazy child-note promotion (creating the child file and updating the parent bullet link only on first non-empty edit) in `apps/ios/HouseholdNotes/WorkspaceStore.swift` and `apps/ios/HouseholdNotes/WorkspaceViews.swift`

---

## Phase 5: User Story 3 - Workflowy-Style Recursive Inline Expansion & Multi-File Editing (Priority: P1)

**Goal**: Expand and collapse linked child `.md` files recursively inline with subtle vertical depth guides, save edits directly to each owning `.md` file, guard cycles cleanly, and persist expansion state per device.
**Independent Test**: Expand `child.md` and `child/grandchild.md` inline inside `README.md`, add `* another level` inside the expanded grandchild branch, verify only `child/grandchild.md` changes while `README.md` stays clean, relaunch app and verify expansion persists locally.

- [X] T009 [US3] Render leading disclosure chevron toggle, subtle depth guide rails, cyclic-link badge (`"Already shown above"`), and virtual empty child placeholder editing inside `apps/ios/HouseholdNotes/BlockNoteEditor.swift`, routing edits, Return, Backspace, checklist toggles, and keyboard actions to `node.ownerPath`
- [X] T010 [US3] Surface save-failure and external-file-conflict banners in `apps/ios/HouseholdNotes/WorkspaceViews.swift` whenever any currently visible `ownerPath` (root or expanded child) has a failed save

---

## Phase 6: User Story 4 - Drag-and-Drop List & Subtree Reordering (Priority: P1)

**Goal**: Enable touch and Mac pointer drag-and-drop reordering of list items and their nested subtrees within the owning file, plus accessible Move up / Move down actions.
**Independent Test**: Drag a parent bullet with nested sub-bullets to a new position in the list and verify the entire subtree moves intact in both UI and saved Markdown.

- [X] T011 [US4] Implement `UICollectionViewDragDelegate` and `UICollectionViewDropDelegate` in `apps/ios/HouseholdNotes/BlockNoteEditor.swift` restricting drops to same-`ownerPath` positions outside the dragged subtree, calling `MarkdownBlocks.moveSubtree(from:to:in:)`, and exposing VoiceOver `Move up` / `Move down` custom actions

---

## Phase 7: User Story 5 - Automatic `README.md` Folder Linking & Deduplication (Priority: P2)

**Goal**: Remove *Also in this folder* and automatically append unlinked directory files and note-bearing subdirectories as deduplicated Markdown bullet links in `README.md` (and leaf companions).
**Independent Test**: Drop loose `3.md` into a folder, open the folder, verify zero *Also in this folder* section and `- [Loose note](3.md)` written to `README.md`; merge duplicate bullets from two offline peers and confirm 1 bullet remains.

- [X] T012 [US5] Replace `unlinkedEntries` / `DirectoryEntry` appendix usage in `apps/ios/HouseholdNotes/WorkspaceStore.swift` with idempotent `reconcileDirectoryLinks(for:)` calling `MarkdownBlocks.reconcileLinks(...)` on open/refresh, and invoke it cleanly from `apps/ios/HouseholdNotes/WorkspaceViews.swift`

---

## Phase 8: Verification, Tests & Real-Device Delivery

- [X] T013 [P] Add unit tests in `apps/ios/HouseholdNotesTests/MarkdownBlocksTests.swift`, create `apps/ios/HouseholdNotesTests/OutlineProjectionTests.swift`, and update `apps/ios/HouseholdNotesTests/WorkspaceStoreTests.swift` covering indent/outdent, subtree DnD move, recursive 3-level projection, cycle detection, per-device `ExpansionStateStore`, and `README.md` auto-linking + deduplication
- [X] T014 Update `apps/ios/HouseholdNotesUIReviewTests/BlockWorkspaceWorkflowTests.swift` for Spec 009 workflows (borderless Markdown, `README.md` auto-links, non-swipe linked-note creation, inline Workflowy expand/edit, and accessible reordering)
- [X] T015 Regenerate Xcode project via `xcodegen generate --spec apps/ios/project.yml`, run full unit tests (`HouseholdNotes`) and UI review + accessibility audits (`HouseholdNotesUIReview`) in Light/Standard and Dark/Accessibility-XXXL on simulator, inspect screenshots, commit, and install Staging builds on Pablo's iPhone and Mac ("Designed for iPad")

## Dependencies & Execution Order

- **Phase 2 (T002–T004)** blocks Phases 3–7; T002, T003, and T004 touch independent files and can be implemented together.
- **Phase 3–6 (T005–T011)** build the cohesive borderless outliner in `BlockNoteEditor.swift` + `WorkspaceViews.swift` + `WorkspaceStore.swift`.
- **Phase 7 (T012)** removes the obsolete appendix and wires `reconcileDirectoryLinks(for:)`.
- **Phase 8 (T013–T015)** validates all stories via unit tests, simulator UI/accessibility audits, and real device + Mac installs.
