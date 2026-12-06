# Implementation Plan: Markdown Outliner & Workflowy-Style Child Expansion

**Branch**: `master` | **Date**: 2026-12-06 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/009-markdown-outliner-navigation/spec.md`

## Summary

Retire the native list-cell (`UICollectionLayoutListConfiguration`), swipe-action, and *Also in this folder* appendix UI from Spec 006 in favor of a borderless Markdown outliner editor with:
1. Plain vertical self-sizing Markdown rendering (zero list separators, zero swipe actions, zero list-cell backgrounds) where plain indented bullets remain ordinary nested Markdown.
2. Explicit non-swipe linked-note creation (keyboard formatting bar + context menu) with lazy file creation, tap-to-zoom navigation, independent checklist toggle, and inline label editing.
3. Workflowy-style recursive inline expand/collapse and live inline editing across linked child `.md` files (`OutlineProjection`), with ancestor cycle detection and per-device local expansion persistence (`ExpansionStateStore` in `UserDefaults`).
4. Native drag-and-drop list/subtree reordering (`UICollectionViewDragDelegate` / `UICollectionViewDropDelegate`) within each owning file on both touch (iPhone/iPad) and pointer (Mac), plus VoiceOver move-up/move-down custom actions.
5. Automatic `README.md` (and leaf companion) folder link reconciliation with deterministic multi-peer deduplication in `WorkspaceStore` + `MarkdownBlocks`, completely removing the separate *Also in this folder* section.

## Technical Context

**Language/Version**: Swift 5 (`apps/ios/`)  
**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView` with plain vertical compositional layout, `UICollectionViewDragDelegate`/`DropDelegate`, `UIContextMenuConfiguration`, `UITextView`), existing `NotesPeer` Swift package (Loro over Iroh)  
**Storage**: Existing real UTF-8 `.md` files in `WorkspaceStore` (`LocalNotes` / `NotesFolder`); per-device expansion state persisted locally in `UserDefaults` (`ExpansionStateStore`, isolated per `HOUSEHOLD_NOTES_UI_REVIEW_ID` in UI review)  
**Testing**: `XCTest` (`HouseholdNotesTests`) and `XCUITest` + `performAccessibilityAudit()` (`HouseholdNotesUIReviewTests`) on `Household Notes UI Review` (iOS 26.5) simulator in Light/Standard and Dark/Accessibility-XXXL, plus physical iPhone and Mac ("Designed for iPad") verification  
**Target Platform**: iOS 17.5+ (iPhone compact, iPad regular, and macOS Apple Silicon "Designed for iPad")  
**Performance Goals**: Instant inline expansion/collapse, 60–120fps scrolling and drag-and-drop reordering, zero keystroke lag across expanded multi-file trees  
**Constraints**: Preserve existing peer sync, invites, roster, `NoteDocument` frontmatter properties, save-failure/conflict recovery banners, and Option A relative link layout; update `apps/ios/project.yml` if source membership changes and regenerate `HouseholdNotes.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`

## Constitution Check

| Principle | Before Design | After Phase 1 Design |
|-----------|---------------|----------------------|
| I. Household Control | Pass — existing device auth, invites, and workspace boundaries unchanged. | Pass — path resolution rejects traversal outside workspace root; external URLs never expand as workspace files. |
| II. Privacy by Default | Pass — no telemetry, no note body logging, expansion state stays local on device. | Pass — `ExpansionStateStore` stores workspace-relative path keys only in device-local `UserDefaults` (never synced, never logged). |
| III. Clear App Ownership | Pass — eliminates app-only *Also in this folder* UI and avoids polluting shared `.md` frontmatter with view state. | Pass — `README.md` contains standard CommonMark links; plain nested bullets stay plain Markdown; expanded edits save directly to each owning `.md` file. |
| IV. Reliable and Reversible Changes | Pass — lazy linked-note creation prevents empty orphans; save-failure recovery stays intact. | Pass — `MarkdownBlocks.reconcileLinks` is idempotent and deduplicates concurrent offline peer appends; save failures on expanded child files surface the recovery banner with the draft preserved. |
| V. Verification on Real Workflows | Pass — unit tests + simulator UI/accessibility tests + real iPhone & Mac verification. | Pass — full unit coverage for subtree DnD, recursive projection, cycle guards, and `README.md` deduplication, plus Light/Standard & Dark/AXXXL simulator audits and device installs. |

## Project Structure

### Documentation (this feature)

```text
specs/009-markdown-outliner-navigation/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── contracts/
│   └── outliner-ui.md
├── checklists/
│   └── requirements.md
├── quickstart.md
└── tasks.md
```

### Source Code (repository root)

```text
apps/ios/
├── project.yml                                             # Regenerate HouseholdNotes.xcodeproj via xcodegen
├── HouseholdNotes/
│   ├── MarkdownBlocks.swift                                # Extend with indentBlock, subtreeRange, moveSubtree, moveSubtreeByStep, reconcileLinks (append + dedupe)
│   ├── OutlineProjection.swift                             # NEW: OutlineNode, OutlineProjection.build (recursive multi-file + cycle guard + matching heading skip), ExpansionStateStore (per-device UserDefaults)
│   ├── WorkspaceStore.swift                                # Replace unlinkedEntries appendix usage with reconcileDirectoryLinks(for:), add inline child promotion helper, multi-file save-failure check
│   ├── MarkdownEditorControls.swift                        # Remove dead Spec 005 classes (MarkdownTextView/Presentation/Gutter), add Indent, Outdent, and Create Linked Note actions to MarkdownKeyboard
│   ├── BlockNoteEditor.swift                               # Rebuild as borderless Markdown outliner (plain compositional layout, zero separators/swipes, inline expand/collapse toggle, context menu, native DnD subtree reorder, multi-file edit routing, VoiceOver custom actions)
│   ├── WorkspaceViews.swift                                # Wire ExpansionStateStore, reconcileDirectoryLinks on open/refresh, multi-file save-failure banner, remove unlinkedEntries prop
│   └── HouseholdNotesApp.swift                             # Inject ExpansionStateStore scoped to preferences UserDefaults
├── HouseholdNotesTests/
│   ├── MarkdownBlocksTests.swift                           # Add tests for indent/outdent, subtree DnD move, and README link append + duplicate deduplication
│   ├── OutlineProjectionTests.swift                        # NEW: recursive 3-level projection, cycle detection, matching heading suppression, empty child branch, per-device ExpansionStateStore persistence
│   └── WorkspaceStoreTests.swift                           # Update directory tests for auto-appended README links + multi-peer deduplication
└── HouseholdNotesUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift                   # Update UI review & accessibility audit tests for borderless Markdown, README auto-links, non-swipe linked-note creation, inline Workflowy expand/edit, and accessible reordering
```

## Complexity Tracking

- **Retiring superseded code**: Removes `UICollectionLayoutListConfiguration`, swipe actions, `UnlinkedEntryCell`, `DirectoryEntry` appendix rendering, and unused Spec 005 `MarkdownTextView`/`MarkdownPresentation`/`MarkdownGutter` classes so the codebase reflects Spec 009 directly with zero dead parallel paths.
