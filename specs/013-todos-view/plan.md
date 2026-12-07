# Implementation Plan: Workspace Todos View

**Branch**: `master` (tracked as `013-todos-view`) | **Date**: 2026-12-07 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/013-todos-view/spec.md`

## Summary

Add a **Todos** view to Spiti+—reached via a new **Views** section on the **Home** tab (no new bottom tab or sidebar item)—that aggregates every non-empty unmarked Markdown checkbox (`- [ ]`, `* [ ]`, `+ [ ]`) across all workspace pages (notes, nested folders, and `/crm/` contacts), grouped by source page. Build a cached, pure-Swift todo index and filter/sort engine (`TodosModel.swift`) powered by existing `MarkdownBlocks.parse` and `NoteDocument` metadata—with zero changes to Markdown syntax or Rust peer sync—supporting direct checkbox completion with transient **Undo**, push navigation back-preserving source-page editing, combinable filters (typo-tolerant search, Due status, `#tags` on item or page, Person via `Assigned to` / `@mention`, and Page/Folder Scope), and persistent page-group sorting led by **Most Recent** recency alongside **Oldest First**, **Due Date**, **Page Name**, and **Most Todos**.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+)  
**Primary Dependencies**: SwiftUI, UIKit — all Apple system frameworks; reuses Spiti+'s existing `MarkdownBlocks`, `NoteDocument`, `WorkspaceIndex`, `WorkspaceStore`, `WorkspaceDestinationRouter`, `TagFlowLayout`, and `HighContrastTint` with zero new third-party or Rust dependencies  
**Storage**: Existing Markdown files via `WorkspaceStore` (Loro/SQLite via `NotesPeer` on iOS/Mac synced mode, or `NotesFolder` on Mac local folder mode); sort preference persisted in `UserDefaults` (isolated by `SPITI_UI_REVIEW_ID` during UI review tests)  
**Testing**: `SpitiTests` (XCTest unit tests in `TodosTests.swift` using disposable temp workspaces) and `SpitiUIReviewTests` (XCUITest simulator visual + `performAccessibilityAudit()` runs in Light/Standard and Dark/AXXXL + Mac Catalyst build check)  
**Target Platform**: iOS 17.5+ (iPhone compact `TabView`, iPad regular `NavigationSplitView`) and Mac Catalyst 14.5+  
**Project Type**: Native iOS / Mac Catalyst app (`apps/ios/`)  
**Performance Goals**: Single-pass todo extraction inside `WorkspaceIndex.build` cached per `WorkspaceStore.revisionTick`; < 50ms synchronous indexing and < 5ms in-memory filtering/sorting across 100+ workspace pages  
**Constraints**: Zero Markdown file format pollution (plain human-readable `- [ ]` checkboxes only); 100% offline-capable; safe checkbox relocation under concurrent Iroh edits; ≥ 44×44pt touch targets and full Dynamic Type / VoiceOver / Dark Mode support; preserve concurrent `master` work (including Spec 012)  
**Scale/Scope**: 2 new app Swift files (`TodosModel.swift`, `TodosView.swift`), 1 new unit test file (`TodosTests.swift`), targeted updates to `HomeView.swift`, `WorkspaceIndex.swift`, `WorkspaceStore.swift`, `apps/ios/DESIGN.md`, and `BlockWorkspaceWorkflowTests.swift` (zero changes to `WorkspaceTab`, `WorkspaceSplitView`, `WorkspaceSidebarOutlineView`, or `SpitiCommands`)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — All checkbox completions are strictly user-initiated taps inside the app; no autonomous background writes or external automation triggers are introduced.
- **II. Privacy by Default**: Passes — Operates strictly on local workspace Markdown files already authorized on the device; sends zero data to external services beyond existing household peer sync and writes no todo text to diagnostic logs.
- **III. Clear App Ownership**: Passes — Reuses Spiti+'s existing plain-text Markdown files, YAML frontmatter (`due:`, `Assigned to:`, `icon:`), inline `#hashtags`, `@mentions`, and `updatedAt` timestamps with zero proprietary metadata injected into Markdown files and zero Rust/backend changes.
- **IV. Reliable and Reversible Changes**: Passes — Checkbox completion reuses `MarkdownBlocks.toggleAndSortChecklist` + `NoteDocument.replacingBody(with:)` with safe line relocation if concurrent remote edits shifted offsets, surfaces a single-tap **Undo** banner to revert accidental completions, and preserves local drafts with retry UI if a save fails.
- **V. Verification on Real Workflows**: Passes — Verified via deterministic unit tests (`TodosTests.swift`) on disposable synthetic workspaces, real compact iPhone simulator UI review tests with `performAccessibilityAudit()` in Light/Standard and Dark/AXXXL, and Mac Catalyst build verification.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design (`data-model.md`, `contracts/todos-ui-contract.md`, `quickstart.md`).

## Project Structure

### Documentation (this feature)

```text
specs/013-todos-view/
├── spec.md                              # Feature specification
├── plan.md                              # This file ($speckit-plan output)
├── research.md                          # Phase 0 technical, UX heuristic & HIG decisions
├── data-model.md                        # Phase 1 entities, filter algebra, sort comparators & state flow
├── quickstart.md                        # Phase 1 end-to-end validation guide
├── contracts/
│   └── todos-ui-contract.md             # Phase 1 iOS/iPad/Mac UI, navigation & accessibility contract
└── tasks.md                             # Phase 2 output ($speckit-tasks — not created here)
```

### Source Code (repository root)

```text
apps/ios/
├── DESIGN.md                            # UPDATE: Document Home Views section and Todos grouped list, filters, sort & Undo pattern
├── project.yml                          # No schema change needed (Spiti/ & SpitiTests/ auto-include new Swift files); regenerate Spiti.xcodeproj with xcodegen
├── Spiti/
│   ├── TodosModel.swift                 # NEW: WorkspaceTodoItem, WorkspaceTodoPageGroup, TodoFilterState, TodoSortOption, CompletedTodoUndo, extraction/filter/sort engine
│   ├── TodosView.swift                  # NEW: TodosView (.searchable, Filter & Sort menus, quick chips, grouped sections, checkbox toggle + Undo banner, empty states)
│   ├── HomeView.swift                   # UPDATE: Add "Views" section with "Todos" row (icon + open count) pushing TodosView and WorkspaceDestinationRouter inside Home's NavigationStack
│   ├── WorkspaceIndex.swift             # UPDATE: Expose TypoQuery internally; capture icon/assignedTo on summary & compute cached open-todo snapshot during WorkspaceIndex.build
│   └── WorkspaceStore.swift             # UPDATE: Add safe setTodoChecked(...) helper (with offset relocation fallback & undo payload) preserving frontmatter and auto-sort
├── SpitiTests/
│   └── TodosTests.swift                 # NEW: Unit tests for extraction edge cases, all 5 sort orders, combinable filters, duplicate-line toggling, relocation fallback, and Undo
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift# UPDATE: Add testTodosViewGroupingFiltersSortingAndToggle covering Home -> Views -> Todos, grouping, sorting, filters, toggle+Undo, page push+Back, and accessibility audit
```

**Structure Decision**: Keep all logic cleanly inside `apps/ios/` with zero Rust (`crates/notes-peer`) or backend modifications. Isolating extraction, filtering, and sorting in `TodosModel.swift` keeps `TodosView.swift` declarative and makes every edge case directly unit-testable without UI rendering. Caching open todos inside `WorkspaceIndex.build` (already keyed on `WorkspaceStore.revisionTick`) guarantees instant filtering and sorting with zero per-keystroke disk or parser overhead.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
