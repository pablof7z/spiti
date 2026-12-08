# Tasks: Page Outline Mode (Bulk Descendant Creation)

**Input**: Design documents from `/specs/014-page-outline-mode/`  
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/outline-mode-contract.md](contracts/outline-mode-contract.md), [quickstart.md](quickstart.md)

**Tests**: Included per Constitution Principle V ("Verification on Real Workflows") and [quickstart.md](quickstart.md) — unit tests (`PageOutlineTests.swift`) and end-to-end simulator UI review + accessibility tests (`BlockWorkspaceWorkflowTests.swift`).

**Organization**: Tasks are grouped by user story so each increment can be built and verified cleanly.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story from [spec.md](spec.md) (`US1`, `US2`, `US3`, `US4`)
- Exact repository-relative file paths included in every task

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure project generation and baseline workspace cleanliness before introducing new Swift files.

- [X] T001 Verify `apps/ios/project.yml` auto-includes `apps/ios/Spiti/` and `apps/ios/SpitiTests/` and confirm clean baseline before editing

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core pure-Swift outline model types and line/column parser shared by all user stories.

**⚠️ CRITICAL**: Complete before User Story phases.

- [X] T002 Create core entities (`OutlineHydratedPage` with `data-model.md#1-outlinehydratedpage` fields `OutlineHydratedPage.path`, `OutlineHydratedPage.originalSource`, `OutlineHydratedPage.strippedHeadingLine`, `OutlineHydratedPage.originalHeadingTitle`, `OutlineHydratedPage.originalLinkLabel`, `OutlineHydratedPage.hadHydratedBody`; `OutlineSessionSnapshot` with `data-model.md#2-outlinesessionsnapshot` fields `OutlineSessionSnapshot.rootPath`, `OutlineSessionSnapshot.initialBuffer`, `OutlineSessionSnapshot.hydratedPages`, `OutlineSessionSnapshot.hydratedLinkTargets`, `OutlineSessionSnapshot.originalSources`; `OutlineLine` and `OutlineListItemMeta` with `data-model.md#3-outlineline-internal-parser-token` and `data-model.md#4-outlinelistitemmeta` fields `OutlineLine.leadingCols`, `OutlineLine.isBlank`, `OutlineLine.isInsideFence`, `OutlineLine.listItem`, `OutlineListItemMeta.markerPrefix`, `OutlineListItemMeta.displayLabel`, `OutlineListItemMeta.linkTarget`, `OutlineListItemMeta.isExternalLink`; `OutlineCommitPlan` with `data-model.md#5-outlinecommitplan` fields `OutlineCommitPlan.writes`, `OutlineCommitPlan.createdPaths`, `OutlineCommitPlan.updatedPaths`, `OutlineCommitPlan.rootChanged`) in `apps/ios/Spiti/PageOutlineModel.swift`
- [X] T003 [P] Add `OutlineConflict` (`data-model.md#6-outlinecommitresult--outlineconflict` `OutlineConflict.changedPaths`) and `OutlineCommitResult` types in `apps/ios/Spiti/WorkspaceStore.swift`

**Checkpoint**: Core outline types compile cleanly and can support all four user stories.

---

## Phase 3: User Story 1 - Outline and materialize nested descendant pages in one pass (Priority: P1) 🎯 MVP

**Goal**: Parse any nested outline (bullets, checklists, ordered lists, indented continuation prose, fenced code blocks, variable indent widths) into `OutlineCommitPlan` creating Option A companion `.md` files only for branches with indented content while keeping leaf items and surrounding prose inline.

**Independent Test**: Run `PageOutlineTests` covering the canonical `/path1/README.md` example (`path1/item-2.md` and `path1/item-2/child-1.md` created; leaves untouched), leaf parent (`trips/greece.md` → `trips/greece/athens.md`), checklists/ordered lists, 4-space/tab indents, fenced code blocks, duplicate sibling names, and external/CRM links.

### Implementation for User Story 1

- [X] T004 [US1] Implement fenced-code-aware column line tokenizer and blank-line lookahead child-span extractor in `apps/ios/Spiti/PageOutlineModel.swift` (`PageOutlineEngine`)
- [X] T005 [US1] Implement recursive `PageOutlineEngine.planCommit(buffer:snapshot:existingPaths:textForPath:creatorReference:)` in `apps/ios/Spiti/PageOutlineModel.swift` enforcing branch-only materialization, `WorkspacePath.proposeChildPath` collision-safe path reservation, `WorkspacePath.relativeLink` parent rewriting, marker preservation, `Created by` stamping on new files, and POSIX trailing newline normalization
- [X] T006 [US1] Add unit tests for canonical `/path1/README.md` bulk creation, leaf parent companion paths, checklists/ordered lists, 4-space/tab de-indentation, fenced code blocks, duplicate sibling collision avoidance, empty bullet labels, and external/CRM link exclusions in `apps/ios/SpitiTests/PageOutlineTests.swift`

**Checkpoint**: User Story 1 pure materialization engine passes all deterministic unit tests.

---

## Phase 4: User Story 2 - View, edit, and extend existing linked descendants in Outline Mode (Priority: P1)

**Goal**: Recursively hydrate existing linked workspace descendant `.md` pages on Outline Mode entry (omitting duplicate leading `# Heading` lines, preserving YAML frontmatter out-of-band, guarding cycles/duplicate links) and commit round-trip updates non-destructively.

**Independent Test**: Run `PageOutlineTests` verifying multi-level hydration, no-op close (`.noChanges`), frontmatter preservation on edit, label rename updating matching H1 heading while preserving path, re-parented hydrated link preservation, non-destructive empty-body update, and cycle/duplicate link guards.

### Implementation for User Story 2

- [X] T007 [US2] Implement recursive `PageOutlineEngine.hydrate(rootPath:existingPaths:textForPath:maxDepth:)` in `apps/ios/Spiti/PageOutlineModel.swift` with `visited` cycle/duplicate guard, max depth 12, `/crm/` exclusion, leading H1 stripping into `OutlineHydratedPage`, and `hydratedLinkTargets` capture
- [X] T008 [US2] Extend `PageOutlineEngine.planCommit` in `apps/ios/Spiti/PageOutlineModel.swift` to reuse hydrated canonical paths (including re-parented links via `hydratedLinkTargets`), restore/update stripped `# Heading` lines, preserve YAML frontmatter via `NoteDocument.replacingBody(with:)`, and handle cleared-body hydrated links non-destructively
- [X] T009 [US2] Add unit tests for recursive hydration, unchanged no-op commits, YAML frontmatter preservation, label renames, re-parented hydrated bullets, cleared-body non-destructive updates, cyclic links (`a.md -> b.md -> a.md`), and duplicate links in `apps/ios/SpitiTests/PageOutlineTests.swift`

**Checkpoint**: User Stories 1 and 2 round-trip seamlessly across new and existing linked hierarchies.

---

## Phase 5: User Story 3 - Clean in-place authoring with indent ergonomics and safe exit (Priority: P1)

**Goal**: Replace the page editor in-place inside `WorkspaceDocumentScreen` from `[...]` → **Outline Mode** (no modal, no live count banner, no blue bullet tinting), with touch Indent/Outdent keyboard controls, hardware `Tab`/`Shift+Tab`/`⌘]`/`⌘[`, indent-preserving Return on continuation prose, visual indentation of continuation prose, and leading **Cancel** / trailing **Done** controls.

**Independent Test**: Run `NoteMarkdown` unit tests for continuation-prose indent/outdent/Return and run `SpitiUIReviewTests` exercising `[...]` → **Outline Mode** → typing nested outline + indented prose with Indent/Outdent → **Done** → navigating into created child/grandchild pages → re-opening Outline Mode → **Cancel**, with `performAccessibilityAudit()` passing in Light/Standard and Dark/AXXXL.

### Implementation for User Story 3

- [X] T010 [P] [US3] Extend `NoteMarkdown.indentEdit(outdent:at:includeNonListLines:)` and `NoteMarkdown.returnEdit(at:preserveParagraphIndent:)` in `apps/ios/Spiti/NoteMarkdown.swift` to support indenting/outdenting non-list continuation prose lines (including empty lines at caret) and preserving/stepping out leading indentation on Return
- [X] T011 [P] [US3] Update `MarkdownTextView`, `MarkdownPresentation`, `MarkdownGutter`, and `MarkdownKeyboard` in `apps/ios/Spiti/MarkdownEditorControls.swift` for outline mode: add Outdent (`keyboard-outdent`) and Indent (`keyboard-indent`) 44×44pt keyboard bar buttons (omitting photo), add hardware `Tab`/`Shift+Tab`/`⌘]`/`⌘[` key commands, visually indent continuation prose lines, render all bullets and hydrated link labels in uniform neutral `.label` color (zero blue tinting, zero tappable links), and hide the `[>]` sub-note caret
- [X] T012 [US3] Add `BlockNoteEditorMode` (`.standard` vs `.outline`) to `BlockNoteEditor` and `BlockNoteEditorController` in `apps/ios/Spiti/BlockNoteEditor.swift`, wiring indent/outdent/return behaviors and hiding `DirectoryCardsFooterView` and collaborator markers in `.outline` mode
- [X] T013 [US3] Add **Outline Mode** (`note-outline-mode`) to the `[...]` menu in `apps/ios/Spiti/WorkspaceViews.swift` (hidden for `/crm/` contacts) and implement the in-place editor swap inside `WorkspaceDocumentScreen` with `Outline Mode` subtitle, leading **Cancel** (`outline-cancel-button` + dirty discard confirmation), trailing **Done** (`outline-done-button`), and clean auto-commit on unexpected disappear
- [X] T014 [US3] Add `NoteMarkdown` indent/outdent/return continuation-prose unit tests in `apps/ios/SpitiTests/PageOutlineTests.swift`

**Checkpoint**: User Story 3 delivers the complete in-place Outline Mode editing UX on iPhone, iPad, and Mac Catalyst.

---

## Phase 6: User Story 4 - Offline atomic commit, conflict protection, and save-failure recovery (Priority: P2)

**Goal**: Commit all created and updated files atomically via `WorkspaceStore.applyOutlineCommit`, stamp `Created by` on new files, detect external edits before overwriting, and keep Outline Mode active with a high-contrast **Retry** banner on save failure.

**Independent Test**: Run `PageOutlineTests` verifying atomic `WorkspaceStore.applyOutlineCommit` persistence across store reload, `Created by` stamping, external-change `.conflict(...)` detection and forced overwrite, and injected `beforeSave` `.failed(...)` recovery with retry.

### Implementation for User Story 4

- [X] T015 [US4] Implement `WorkspaceStore.applyOutlineCommit(writes:expectedSources:forceOverwriteConflicts:)` in `apps/ios/Spiti/WorkspaceStore.swift` using `notes.applyWorkspaceChanges(writes:deletes:)` on synced workspaces and coordinated `folder.write` on Mac local folders, with snapshot conflict validation and single `revisionTick` update
- [X] T016 [US4] Wire conflict alert (`Keep Editing` / `Overwrite with Outline`) and high-contrast in-place save-failure retry banner (`outline-save-failure-banner`, `outline-retry-button`) into `WorkspaceDocumentScreen` in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T017 [US4] Add `WorkspaceStore.applyOutlineCommit` unit tests (atomic persistence + reload, `Created by` frontmatter, conflict detection + forced overwrite, save-failure retry recovery) in `apps/ios/SpitiTests/PageOutlineTests.swift`

**Checkpoint**: All four user stories work end-to-end offline and online with atomic saves, conflict protection, and error recovery.

---

## Phase 7: Polish, Documentation & Verification

**Purpose**: Regenerate Xcode project, document the new native pattern, run full unit + UI review + accessibility + Mac Catalyst verification, and inspect screenshots.

- [X] T018 [P] Document in-place Page Outline Mode under Editor / Patterns in `apps/ios/DESIGN.md`
- [X] T019 [P] Add end-to-end UI review test `testPageOutlineModeBulkDescendantCreation` in `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` covering `[...]` → in-place Outline Mode → nested outline + continuation prose → **Done** → link navigation into created child & grandchild → reopen hydration + **Cancel** → `performAccessibilityAudit()`
- [X] T020 Regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen generate --spec apps/ios/project.yml`
- [X] T021 Run `SpitiTests` (`PageOutlineTests` and existing `NoteMarkdownTests` / `MarkdownBlocksTests` / `WorkspaceStoreTests`) via `xcodebuildmcp`
- [X] T022 Run `SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPageOutlineModeBulkDescendantCreation` on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL, export and visually inspect screenshots, and restore simulator settings
- [X] T023 Verify Mac Catalyst compilation (`platform=macOS,variant=Mac Catalyst`) succeeds with zero errors

---

## Dependencies & Execution Order

### Phase Dependencies
- **Phase 1 (Setup)** → **Phase 2 (Foundational)** → **Phase 3 (US1)** → **Phase 4 (US2)** → **Phase 5 (US3)** & **Phase 6 (US4)** → **Phase 7 (Polish & Verification)**
- Within Phase 5, `T010` (`NoteMarkdown.swift`) and `T011` (`MarkdownEditorControls.swift`) are parallelizable before `T012` (`BlockNoteEditor.swift`) and `T013` (`WorkspaceViews.swift`).
- Within Phase 7, `T018` (`DESIGN.md`) and `T019` (`BlockWorkspaceWorkflowTests.swift`) are parallelizable before `T020` (`xcodegen`) and verification (`T021`–`T023`).

### MVP Scope
- **MVP**: Phases 1–3 (`T001`–`T006`) validate the core bulk descendant creation engine; Phases 4–6 complete round-trip hydration, the in-place UI swap, and atomic store commits.
