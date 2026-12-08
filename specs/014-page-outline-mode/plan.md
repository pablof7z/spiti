# Implementation Plan: Page Outline Mode (Bulk Descendant Creation)

**Branch**: `master` (tracked as `014-page-outline-mode`) | **Date**: 2026-12-07 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/014-page-outline-mode/spec.md`

## Summary

Add **Outline Mode** to Spiti+'s page `[...]` (**Note Actions**) menu so a household member can swap the page's editor view **in-place** (no modal sheet or full-screen cover) to a distraction-free outline editor showing the page and its existing linked descendant pages as one continuous indented Markdown outline—with zero live impact count banners and zero blue bullet tinting—and materialize all descendant Markdown pages atomically when closing (**Done**). Build a pure-Swift hydration and materialization engine (`PageOutlineModel.swift`) that expands existing linked descendants on entry (preserving YAML frontmatter and omitting redundant top `# Title` headings), turns every list item with indented content into a standard Option A companion `.md` page while keeping leaf bullets inline, reuses `BlockNoteEditor` in `.outline` mode with touch **Indent/Outdent** + hardware `Tab`/`Shift+Tab`/`⌘]`/`⌘[` + indent-preserving Return, and commits atomically via `WorkspaceStore.applyOutlineCommit` (using `NotesPeer.applyWorkspaceChanges` on synced workspaces) with external-conflict protection and non-destructive error recovery.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+)  
**Primary Dependencies**: SwiftUI, UIKit — Apple system frameworks only; reuses Spiti+'s existing `BlockNoteEditor`, `MarkdownTextView`, `MarkdownPresentation`, `MarkdownGutter`, `MarkdownKeyboard`, `NoteMarkdown`, `NoteDocument`, `NoteSummary`, `WorkspacePath`, `WorkspaceStore`, and `HighContrastTint` with zero third-party or Rust dependencies  
**Storage**: Existing Markdown files via `WorkspaceStore` (atomic multi-file `NotesPeer.applyWorkspaceChanges(writes:deletes:)` on synced iOS/Mac workspaces, coordinated `NotesFolder.write` on Mac local folders); zero new schema, frontmatter keys, or local persistence stores  
**Testing**: `SpitiTests` (XCTest unit tests in `PageOutlineTests.swift` covering canonical parsing, hydration round-trips, edge cases, `NoteMarkdown` indent/return edits, and `WorkspaceStore` atomic commits/conflicts/failures) and `SpitiUIReviewTests` (XCUITest simulator visual + `performAccessibilityAudit()` runs in Light/Standard and Dark/AXXXL + Mac Catalyst build check)  
**Target Platform**: iOS 17.5+ (iPhone compact & iPad regular) and Mac Catalyst 14.5+  
**Project Type**: Native iOS / Mac Catalyst app (`apps/ios/`)  
**Performance Goals**: Zero per-keystroke tree diffing during typing; `PageOutlineEngine.planCommit` on **Done** executes in `< 10ms` for outlines up to 500 lines / 50 descendant pages; single atomic commit with one `revisionTick` update  
**Constraints**: Zero proprietary metadata in Markdown files (pure CommonMark compatible with Obsidian/Git/peer sync); 100% offline-capable; strictly non-destructive (never deletes `.md` files silently); in-place editor swap (no modal); zero status count banners or blue bullet tinting; external-change conflict detection before overwrite; ≥ 44×44pt touch targets and full Dynamic Type / VoiceOver / Dark Mode compliance; preserve concurrent uncommitted changes on `master` (e.g., `SettingsView.swift`)  
**Scale/Scope**: 1 new app Swift file (`PageOutlineModel.swift`), 1 new unit test file (`PageOutlineTests.swift`), targeted updates to `NoteMarkdown.swift`, `MarkdownEditorControls.swift`, `BlockNoteEditor.swift`, `WorkspaceStore.swift`, `WorkspaceViews.swift`, `apps/ios/DESIGN.md`, and `BlockWorkspaceWorkflowTests.swift` (zero Rust or backend modifications)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — Outline Mode is strictly user-initiated from a page's `[...]` menu and only writes when the user closes via **Done** (or clean auto-commit on unexpected disappear); **Cancel** discards without writing. Zero autonomous background writes or external automation triggers.
- **II. Privacy by Default**: Passes — Operates solely on local workspace Markdown files already authorized on the device; sends zero data to external services outside existing household peer sync and logs zero note text.
- **III. Clear App Ownership**: Passes — Produces plain human-readable CommonMark `.md` files at standard Option A companion paths (`path1/item-2.md`, `path1/item-2/child-1.md`) with standard relative links and zero proprietary outline syntax or frontmatter flags.
- **IV. Reliable and Reversible Changes**: Passes — Uses atomic multi-file commits (`applyWorkspaceChanges`), checks snapshot baselines to prevent clobbering external edits, never deletes existing files silently, preserves existing YAML frontmatter, and keeps the outline editor active with a **Retry** banner if any write fails.
- **V. Verification on Real Workflows**: Passes — Verified via deterministic unit tests (`PageOutlineTests.swift`) on disposable temp workspaces, real compact iPhone simulator UI review tests with `performAccessibilityAudit()` in Light/Standard and Dark/AXXXL, and Mac Catalyst compilation check.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design (`data-model.md`, `contracts/outline-mode-contract.md`, `quickstart.md`).

## Project Structure

### Documentation (this feature)

```text
specs/014-page-outline-mode/
├── spec.md                              # Feature specification (user stories, canonical example, confirmed decisions, FRs, SCs)
├── plan.md                              # This file ($speckit-plan output)
├── research.md                          # Phase 0 technical, algorithmic, UX heuristic & HIG decisions
├── data-model.md                        # Phase 1 entities, hydration & materialization algorithms, state machine
├── quickstart.md                        # Phase 1 end-to-end validation guide
├── contracts/
│   └── outline-mode-contract.md         # Phase 1 in-place UI, editor, persistence & accessibility contract
└── tasks.md                             # Phase 2 output ($speckit-tasks — not created here)
```

### Source Code (repository root)

```text
apps/ios/
├── DESIGN.md                            # UPDATE: Document in-place Page Outline Mode pattern under Editor / Patterns
├── project.yml                          # No schema change needed (Spiti/ & SpitiTests/ auto-include new Swift files); regenerate Spiti.xcodeproj with xcodegen
├── Spiti/
│   ├── PageOutlineModel.swift           # NEW: OutlineSessionSnapshot, OutlineHydratedPage, OutlineCommitPlan, PageOutlineEngine (hydrate + column-aware parser + recursive materialize)
│   ├── NoteMarkdown.swift               # UPDATE: Optional includeNonListLines on indentEdit and preserveParagraphIndent on returnEdit for indented continuation prose
│   ├── MarkdownEditorControls.swift     # UPDATE: Outline mode keyboard Indent/Outdent buttons, Tab/Shift+Tab/Cmd+]/Cmd+[ commands, continuation prose visual indent, uniform neutral bullet/link styling
│   ├── BlockNoteEditor.swift            # UPDATE: BlockNoteEditorMode (.standard vs .outline) wiring indent/outdent/return, suppressing link nav/caret/directory cards/live markers in .outline mode
│   ├── WorkspaceStore.swift             # UPDATE: Add OutlineCommitResult, OutlineConflict, and atomic applyOutlineCommit(writes:expectedSources:forceOverwriteConflicts:)
│   └── WorkspaceViews.swift             # UPDATE: Add "Outline Mode" item in [...] menu and swap editor in-place inside WorkspaceDocumentScreen (Cancel/Done toolbar, discard/conflict/retry handling)
├── SpitiTests/
│   └── PageOutlineTests.swift           # NEW: Unit tests for canonical /path1/README.md example, hydration round-trips, edge cases, indent/return edits, and atomic commit/conflict/failure recovery
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift# UPDATE: Add testPageOutlineModeBulkDescendantCreation exercising [...] -> in-place Outline Mode -> nested outline + prose -> Done -> created links/pages -> accessibility audit
```

**Structure Decision**: Keep all outline logic cleanly inside `apps/ios/` with zero Rust (`crates/notes-peer`) or backend modifications, and zero modal wrapper views. Isolating hydration, column-based tree parsing, and recursive commit planning inside pure-Swift `PageOutlineModel.swift` enables exhaustive, sub-second unit testing of every Markdown indentation and round-trip edge case, while swapping `BlockNoteEditor` in-place inside `WorkspaceDocumentScreen` keeps the UI quiet, immediate, and consistent across iPhone, iPad, and Mac Catalyst.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
