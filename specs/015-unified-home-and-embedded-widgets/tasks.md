---
description: "Dependency-ordered task list for Spec 015 — Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links"
---

# Tasks: Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links

**Input**: Design documents from `/specs/015-unified-home-and-embedded-widgets/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `quickstart.md`

## Phase 1: Setup

**Purpose**: Verify workspace prerequisites and clean baseline before modifying shared files

- [X] T001 Coordinate with concurrent Spec 014 work in `master` and confirm baseline `apps/ios/project.yml` membership before regenerating `apps/ios/Spiti.xcodeproj`

---

## Phase 2: Foundational (Pure-Swift Models & Evaluators)

**Purpose**: Pure-Swift parsing and evaluation models shared by embedded widgets, special `[[todo:...]]` links, and editor presentation (no conflicts with existing views)

- [X] T002 [P] Implement `EmbeddedWidgetKind`, `EmbeddedWidgetConfig` (`data-model.md`: `EmbeddedWidgetConfig.limit`, `EmbeddedWidgetConfig.pathPattern`, `EmbeddedWidgetConfig.excludePinned`, `EmbeddedWidgetConfig.includeContacts`, `EmbeddedWidgetConfig.days`, `EmbeddedWidgetConfig.hasInvalidPattern`), `EmbeddedWidgetBlock` (`data-model.md`: `EmbeddedWidgetBlock.id`, `EmbeddedWidgetBlock.kind`, `EmbeddedWidgetBlock.fullRange`, `EmbeddedWidgetBlock.lineRange`, `EmbeddedWidgetBlock.config`, `EmbeddedWidgetBlock.rawBody`), fenced-block parser, and `WorkspaceIndex` evaluator in `apps/ios/Spiti/EmbeddedWidgetModel.swift`
- [X] T003 [P] Implement `TodoPropertyFilter` (`data-model.md`: `TodoPropertyFilter.key`, `TodoPropertyFilter.normalizedKey`, `TodoPropertyFilter.value`), `TodoPathPatternFilter` (`data-model.md`: `TodoPathPatternFilter.rawPattern`, `TodoPathPatternFilter.normalizedPattern`, `TodoPathPatternFilter.usesFallbackPrefix`), `TodoViewLaunch` (`data-model.md`: `TodoViewLaunch.title`, `TodoViewLaunch.initialFilter`, `TodoViewLaunch.initialSort`, `TodoViewLaunch.pendingPersonQuery`), `TodoLinkSpan` (`data-model.md`: `TodoLinkSpan.fullRange`, `TodoLinkSpan.labelRange`, `TodoLinkSpan.displayLabel`, `TodoLinkSpan.rawQuery`, `TodoLinkSpan.launch`, `TodoLinkSpan.lineLocation`), and `TodoLinkParser` (including `spiti-todo-link://` URL encoding/decoding) in `apps/ios/Spiti/TodoLinkModel.swift`
- [X] T004 [P] Implement `EmbeddedWidgetCardView` (live interactive Pinned/Recent/Due card, empty state, Edit button, Dynamic Type + Accessibility support) in `apps/ios/Spiti/EmbeddedWidgetView.swift`

**Checkpoint**: All new pure-Swift widget/link models and SwiftUI widget card compile cleanly and can be unit-tested independently.

---

## Phase 3: User Story 1 — Unified Home Destination for Notes and Navigation (Priority: P1) 🎯 MVP

**Goal**: Unify `Home` and `Notes` into a single **Home** destination rooted at `/README.md` across iPhone (`TabView`), iPad/Mac (`NavigationSplitView` + sidebar), and keyboard commands, with Settings leading and Search/Actions/New trailing on compact iPhone Home root.

**Independent Test**: Open Spiti+ on iPhone and Mac Catalyst; verify only **Home** and **Contacts** appear as top-level destinations, **Home** opens `/README.md`, iPhone Home toolbar shows Settings leading and Search/Actions/New trailing, opening a note from Home stays in Home so Back returns directly to Home, and `⌘1`/`⌘2` navigate to Home/Contacts.

- [X] T005 [US1] Reduce `WorkspaceTab` (`data-model.md`: `WorkspaceTab`) to `.home` and `.contacts`, add `.todos(TodoViewLaunch)` to `WorkspaceDestination` (`data-model.md`: `WorkspaceDestination`), remove `HomeTabView` usage, wire Settings (leading) + Search/Actions/New (trailing) on compact Home root, and ensure all Home note opens stay in `homeNavPath` in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T006 [US1] Update `WorkspaceSidebarSelection` (`data-model.md`: `WorkspaceSidebarSelection`) to remove `.notesRoot` (mapping `.home` to `/README.md`) and support pushing `.todos(TodoViewLaunch)` in the detail `NavigationStack` in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T007 [US1] Remove `.notesRoot` row from sidebar top section so only `.home` and `.contacts` appear above the workspace note tree (mapping root drag-and-drop and context menu to `.home`) in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`
- [X] T008 [US1] Update Go menu commands (`⌘1` Home, `⌘2` Contacts, remove separate Notes command) in `apps/ios/Spiti/SpitiCommands.swift`
- [X] T009 [US1] Retire unused `HomeTabView` in `apps/ios/Spiti/HomeView.swift` (delete file once all call sites and tests are migrated)

**Checkpoint**: User Story 1 works end-to-end with 2 top-level destinations (**Home** and **Contacts**) and zero cross-tab teleportation.

---

## Phase 4: User Story 2 — Embedded Markdown Widgets for Pinned and Recently Modified Entries (Priority: P1)

**Goal**: Render Obsidian/Opensidian-style fenced Markdown widget blocks (`pinned`, `recent`, `due`) live inline inside `BlockNoteEditor`, allow toggling into plain-text Markdown editing, auto-refresh on workspace changes, add an Insert helper, and suppress duplicate root directory cards on `/README.md` when a `recent` widget is present.

**Independent Test**: Place ```` ```pinned ```` and ```` ```recent ```` blocks in `/README.md` (and a scoped ```` ```recent ```` block with `path:` in a nested note); verify live inline rendering, item tap navigation on current stack, Edit button / cursor source editing, live update on pin/edit, Insert helper, and root card deduplication.

- [X] T010 [US2] Extend `MarkdownPresentation` to detect `EmbeddedWidgetBlock` spans (skipping in `isOutlineMode`), suppress non-anchor glyphs when cursor is outside the block, reserve exact measured vertical height via `NSParagraphStyle`, and expose widget spans to the editor in `apps/ios/Spiti/MarkdownEditorControls.swift`
- [X] T011 [US2] Host `UIHostingController<EmbeddedWidgetCardView>` subviews inside `BlockNoteEditorController`'s `textView`, measure dynamic heights for `MarkdownPresentation`, support Edit button and cursor-based live/source toggling, exclude hosting page from `recent`, and lay out `DirectoryCardsFooterView` cleanly below any embedded widgets in `apps/ios/Spiti/BlockNoteEditor.swift`
- [X] T012 [US2] Wire `store.index` widget evaluation, tap-to-open navigation, `[...]` → **Insert** submenu (`Pinned Widget`, `Recent Widget`, `Due Widget`, `Todos Link`), and root `DirectoryCardsFooterView` suppression when `/README.md` contains a `recent` widget in `apps/ios/Spiti/WorkspaceViews.swift`

**Checkpoint**: Embedded Markdown widgets render live, edit cleanly as plain text, and sync/refresh automatically across iPhone, iPad, and Mac.

---

## Phase 5: User Story 3 — Special Inline Links to Unfiltered and Pre-Filtered Todos Views (Priority: P1)

**Goal**: Parse and render inline `[[todo:<query>|<label>]]` links cleanly in Markdown notes, extend `TodosModel` with path-pattern and YAML frontmatter property filtering, and push pre-filtered `TodosView` with removable filter chips and Back-preserving navigation.

**Independent Test**: Tap `[[todo:|Open TODO view]]` and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` in notes; verify clean label rendering, unfiltered and filtered Todos results, removable active filter chips, drill-down Back preservation, and raw source editing when cursor enters the link.

- [X] T013 [US3] Extend `WorkspaceTodoPageGroup` with `frontmatterProperties` (`data-model.md`: `WorkspaceTodoPageGroup.frontmatterProperties`) and `TodoFilterState` with `pathPattern` and `propertyFilters` (`data-model.md`: `TodoFilterState.pathPattern`, `TodoFilterState.propertyFilters`), updating `WorkspaceTodoExtractor`, `filteredAndSorted`, `activeFacetCount`, and `reset()` in `apps/ios/Spiti/TodosModel.swift`
- [X] T014 [US3] Update `TodosView` to accept `TodoViewLaunch`, apply initial title/filters/sort (resolving `pendingPersonQuery` against `store.roster`), render removable active filter chips for `pathPattern` and each `propertyFilter`, and keep Back navigation intact in `apps/ios/Spiti/TodosView.swift`
- [X] T015 [US3] Extend `MarkdownPresentation` and `MarkdownGutter` to detect `TodoLinkSpan` (outside code spans/fences, skipped in `isOutlineMode`), render clean clickable label + subtle checklist cue with `spiti-todo-link://` URL, reveal raw syntax when editing, and route taps through `BlockNoteEditor` → `WorkspaceDocumentScreen` to push `.todos(TodoViewLaunch)` in `apps/ios/Spiti/MarkdownEditorControls.swift`, `apps/ios/Spiti/BlockNoteEditor.swift`, and `apps/ios/Spiti/WorkspaceViews.swift`

**Checkpoint**: Unfiltered and pre-filtered `[[todo:...]]` links work from `/README.md`, nested notes, and contact notes across iPhone, iPad, and Mac.

---

## Phase 6: User Story 4 — Starter Home Page & Non-Destructive Upgrade Experience (Priority: P2)

**Goal**: Seed brand-new empty workspaces with a helpful starter `/README.md` (`[[todo:|Open Todos]]`, ```` ```pinned ````, ```` ```recent ````) while leaving existing workspaces' `/README.md` untouched and adding a quick **Todos** shortcut in empty Search.

**Independent Test**: Verify a brand-new workspace opens with starter `/README.md`; verify an existing workspace's `/README.md` is untouched and opening empty Search offers a **Todos** shortcut with open count.

- [X] T016 [US4] Seed default starter `/README.md` for brand-new empty workspaces (never mutating existing `/README.md` content) in `apps/ios/Spiti/WorkspaceStore.swift`
- [X] T017 [US4] Add a quick **Todos** row with live open count to empty-query `WorkspaceSearchSheet` (routing into the active navigation stack) in `apps/ios/Spiti/SearchView.swift` and `apps/ios/Spiti/WorkspaceViews.swift`

---

## Phase 7: Polish, Tests, Xcode Project & Verification

**Purpose**: Comprehensive unit tests, UI review + accessibility verification, Mac Catalyst build, and design documentation updates

- [X] T018 [P] Add unit tests for fenced widget parsing, options, regex fallback, self-exclusion, and `WorkspaceIndex` evaluation in `apps/ios/SpitiTests/EmbeddedWidgetTests.swift`
- [X] T019 [P] Add unit tests for `[[todo:...]]` parsing, `TodoPathPatternFilter`, `TodoPropertyFilter`, code-span exclusion, and `TodosModel` filtering in `apps/ios/SpitiTests/TodoLinkTests.swift` and `apps/ios/SpitiTests/TodosTests.swift`
- [X] T020 Update existing unit and UI review tests (`apps/ios/SpitiTests/Spec010FeatureTests.swift`, `apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift`, `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`) to cover unified 2-tab Home/Contacts, embedded widgets, and `[[todo:...]]` links
- [X] T021 Regenerate Xcode project with `xcodegen generate --spec apps/ios/project.yml` and update `apps/ios/DESIGN.md` with the unified Home, embedded Markdown widget, and `[[todo:...]]` patterns
- [X] T022 Run `SpitiTests` (iOS Simulator + Mac Catalyst) and `SpitiUIReview` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone simulator, inspecting screenshots to verify visual polish and zero accessibility failures

## Dependencies & Execution Order

- **Phase 2 (T002–T004)** runs in parallel immediately (new isolated files, zero collision with Spec 014).
- **Phases 3–6 (T005–T017)** begin once concurrent Spec 014 edits in shared files settle:
  - US1 (T005–T009) establishes the unified `Home` shell and `.todos(TodoViewLaunch)` routing.
  - US2 (T010–T012) adds embedded Markdown widgets into `MarkdownPresentation`, `BlockNoteEditor`, and `WorkspaceViews`.
  - US3 (T013–T015) adds `TodosModel`/`TodosView` property & path filtering and `[[todo:...]]` link parsing/rendering/routing.
  - US4 (T016–T017) adds starter Home content and empty-Search Todos shortcut.
- **Phase 7 (T018–T022)** runs unit tests, XcodeGen, UI review + accessibility audits, and Mac Catalyst build.
