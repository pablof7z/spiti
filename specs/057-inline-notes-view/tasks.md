# Tasks — Inline Notes Views

## Phase 1 — Setup

- [X] T001 Confirm feature context, requirements, existing ignore rules, and validation entry points in `specs/057-inline-notes-view/quickstart.md` and `.gitignore`.

## Phase 2 — Shared foundation

- [X] T002 Add the prepared path and property-selection contract regression cases in `crates/notes-peer/tests/logical_path.rs` and `apps/ios/SpitiTests/InlineViewBlockTests.swift`.
- [X] T003 Carry `BlockPayload.rowProperties` and `WorkspaceView.rowProperties` through the canonical definition and resolution in `apps/ios/Spiti/ViewModels.swift` and `apps/ios/Spiti/MarkdownBlockRenderer.swift` per [authored definition](data-model.md#authored-definition).

## Phase 3 — Insert and edit (US1)

**Independent check:** Both commands insert one block in the originating pane at the invocation caret, and Cancel or Undo restores the original note.

- [X] T004 [US1] Cover insertion and edit through actual editor surfaces, with stale anchors and same-note panes, in `apps/ios/SpitiTests/InlineViewBlockTests.swift` and `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`.
- [X] T005 [US1] Route both insertion actions and Kanban through the initiating editor and its single-use anchor in `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/SegmentedNoteEditor.swift`, `apps/ios/Spiti/SegmentedEditorSession.swift`, and the Command Palette registry per [runtime relationships](data-model.md#runtime-relationships).
- [X] T006 [US1] Connect the shared Notes/Todo form, undoable edits, and form state in `apps/ios/Spiti/SegmentedInlineViewSection.swift`.

## Phase 4 — Relative paths (US2)

**Independent check:** Move a host note with Full View open and verify both result surfaces and the preview use its new directory.

- [X] T007 [US2] Reuse logical parent and lexical path joining in `crates/notes-peer/src/logical_path.rs`, `crates/notes-peer/src/ffi.rs`, and `apps/ios/Spiti/WorkspacePath.swift` per [bound logical filter](data-model.md#runtime-relationships).
- [X] T008 [US2] Prepare relative path operands before matching, share dependency identity and recovery, and bind the Full View projection to its origin in `apps/ios/Spiti/ViewEvaluator.swift`, `apps/ios/Spiti/WorkspaceStore.swift`, `apps/ios/Spiti/ViewDetailView.swift`, and `apps/ios/Spiti/SegmentedInlineViewSection.swift`. Verify shared headless queries in `apps/backend/search-engine/Tests/ViewQueryTests.swift`.

## Phase 5 — Row properties (US3)

**Independent check:** Show ordered status and update values with the sidebar-style unread indicator, clear it by reading, and persist the empty selection.

- [X] T009 [US3] Add hosted hierarchy coverage for selectable fields, list/cards, accessibility, and unread refresh in `apps/ios/SpitiTests/InlineViewBlockTests.swift`.
- [X] T010 [US3] Share resolved Notes list construction, metadata projection, existing native cells and badge, and the picker in `apps/ios/Spiti/SegmentedLinkListSection.swift`, `apps/ios/Spiti/LinkListDisplayCell.swift`, `apps/ios/Spiti/ViewDetailView.swift`, `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`, and `apps/ios/Spiti/SegmentedInlineViewSection.swift` per [row selection](data-model.md#authored-definition).
- [X] T011 [US3] Render evaluated List and Cards inside the existing block and align their Full View behavior in `apps/ios/Spiti/SegmentedInlineViewSection.swift` and `apps/ios/Spiti/ViewDetailView.swift`.

## Phase 6 — Remove Unlinked Pages (US4)

**Independent check:** A note with unlinked children has no footer and opens the child through ordinary navigation or a matching View.

- [X] T012 [US4] Change affected footer expectations and unrelated navigation in `apps/ios/SpitiTests/SegmentedEditorTests.swift`, `apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift`, and `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`.
- [X] T013 [US4] Delete `apps/ios/Spiti/NoteFooterSlotView.swift`, its editor/session state, and Xcode membership through `apps/ios/project.yml`. Preserve authored links, plugin contributions, and sidebar behavior.

## Phase 7 — Verification and delivery

- [ ] T014 Update `apps/ios/DESIGN.md` and `.agents/skills/verify-spiti/features/inlined-views.md` and exercise the scenarios in `specs/057-inline-notes-view/quickstart.md`.
- [ ] T015 Run host Bazel checks, the notes-peer Android binding rebuild on M1, Apple smoke and native checks, and repository guardrails from `specs/057-inline-notes-view/quickstart.md`.
- [ ] T016 Run the mandatory review, verification maintenance, and delivery hooks in `.specify/extensions.yml`.

## Dependencies and execution

The foundation precedes all View stories. US1 establishes the authoring path, US2 binds the query, and US3 projects the evaluated rows. US4 has an independent editor acceptance check. Its tests and source removal can be isolated from query work, with edits to the same editor files applied sequentially. Rust and Swift regression cases can be developed independently of UI fixtures, and Apple runtime and host Rust checks can run independently once the shared bindings build. The first usable increment is a local Notes fence that can be inserted, edited, and evaluated with its existing settings. Complete the other three stories before delivery.
