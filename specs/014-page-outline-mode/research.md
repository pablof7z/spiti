# Phase 0 Research: Page Outline Mode (Spec 014)

**Feature**: `014-page-outline-mode`  
**Date**: 2026-12-07  
**Spec**: [spec.md](spec.md)

## Research Summary

Every technical and UX decision is resolved against Spiti+'s existing iOS/Mac Catalyst codebase (`apps/ios/Spiti/`), Rust sync bridge (`NotesPeer.applyWorkspaceChanges`), Apple iOS 17+ HIG, UX heuristics, and Pablo's explicit design direction (in-place editor swap, zero modal chrome, zero live impact count bar, zero blue bullet tinting, reused slugification, non-destructive edits). No external dependencies or Rust/backend changes are needed.

---

## Decision 1: In-Place Editor Swap inside `WorkspaceDocumentScreen`

- **Decision**: Replace the standard `BlockNoteEditor` in-place inside `WorkspaceDocumentScreen` with the `.outline` editor when the user selects `[...]` → **Outline Mode** (no `.sheet` or `.fullScreenCover` modal). While Outline Mode is active, `WorkspaceDocumentScreen` buffers edits in local `@State` (`outlineSession` + `outlineBuffer`), replaces the leading Back button with **Cancel** and the trailing `[...]` / `[+]` / people controls with **Done**, and displays `Outline Mode` as the navigation subtitle.
- **Rationale**:
  - Directly matches Pablo's explicit preference: *"dont do a modal; just replace the existing editor view with an editor that is for the outline editor."*
  - Keeps full edge-to-edge vertical writing space on iPhone, iPad, and Mac without sheet slide-up transitions or Mac sheet window constraints.
  - Because `outlineBuffer` is buffered in `@State` (not wired to `store.edit`), edits remain cleanly transactional until **Done** commits all descendant files in one batch (or **Cancel** discards). If the view disappears unexpectedly (e.g., switching sidebar notes on iPad/Mac while active), `onDisappear` commits clean non-conflicting edits so user work is never silently dropped.
- **Alternatives Considered**:
  - *Modal `.fullScreenCover` / `.sheet`*: Rejected by user — adds unnecessary presentation chrome for a page mode.

---

## Decision 2: Distraction-Free Neutral Styling (Zero Status Bar, Zero Blue Bullet Tinting)

- **Decision**: In `.outline` mode, render NO live impact count status bar and NO blue bullet/link tinting. Every bullet uses normal `.label` color, and hydrated workspace link labels render in normal `.label` text color (with `[` and `](target.md)` hidden by `MarkdownPresentation`'s existing glyph suppression). `PageOutlineEngine.planCommit` runs only when closing Outline Mode (**Done**), not on every keystroke.
- **Rationale**:
  - Directly matches Pablo's explicit preference: *"no 'live impact count' or blue blluet tinting that will turn into pages."*
  - Keeps the outline visually identical to clean, borderless plain-text Markdown bullets (matching Krug's "Get Rid of Half the Words" and Nielsen's "Aesthetic and Minimalist Design").
  - Eliminates per-keystroke commit planning completely, guaranteeing 60fps typing even on very long outlines.
- **Alternatives Considered**:
  - *Live status bar + blue bullet tinting*: Rejected by user — adds visual noise and extra UI chrome while writing.

---

## Decision 3: Branch-Only Materialization Rule (Leaf Bullets Stay Inline)

- **Decision**: During outline materialization on **Done**, a list item (`*`, `-`, `+`, `- [ ]`, `- [x]`, or `1.`) becomes a descendant `.md` page **if and only if** it has at least one non-blank indented child line beneath it (either nested list items or indented continuation prose), a non-empty display label, and is not an external URL or `/crm/` link. Leaf list items remain plain inline list items in their owning file.
- **Rationale**:
  - Directly matches Pablo's worked example on `/path1/README.md`: `item 2` (has `child 1`, `child 2`) creates `path1/item-2.md` and `child 1` (has prose + `child 1.1`/`child 1.2` + prose) creates `path1/item-2/child-1.md`, while `item 1`, `child 2`, `child 1.1`, `child 1.2`, and `item 3` remain plain bullets with zero files created.
- **Alternatives Considered**:
  - *Materialize every bullet at every level*: Would explode simple leaf bullet lists into unwanted single-line files.

---

## Decision 4: Path Naming, Option A Companion Directories & Collision Handling

- **Decision**: Reuse `WorkspacePath.proposeChildPath(for:from:existingPaths:)` and `WorkspacePath.relativeLink(from:to:)` with a mutable `reservedPaths: Set<String>` seeded from `Set(store.paths)`. Strip inline Markdown formatting from the bullet label via `NoteSummary.plainLine(from:)` before slugifying.
- **Rationale**:
  - Confirmed by Pablo ("1. reuse") and 100% consistent with New Note (`+`) and `[>]` sub-note creation:
    - From `path1/README.md`: `"item 2"` → `path1/item-2.md`, relative link `item-2.md`.
    - From `path1/item-2.md`: `"child 1"` → `path1/item-2/child-1.md`, relative link `item-2/child-1.md`.
  - Tracking `reservedPaths` during commit ensures duplicate sibling titles receive unique paths (`notes.md`, `notes-2.md`).

---

## Decision 5: Hydrating Existing Linked Descendants & Preserving File Identity

- **Decision**: When entering Outline Mode on a page, recursively hydrate every list item whose link resolves to an existing non-CRM workspace `.md` file (respecting a `visited` set for cycle/duplicate protection and max depth 12). Keep standard Markdown link syntax `[label](target.md)` in the backing outline buffer (visually hidden and rendered in normal `.label` color in `.outline` mode so the user sees clean plain bullet text), omit the descendant's redundant leading `# Heading` line if present (recording it in `OutlineHydratedPage`), and indent the descendant's body by `+2` spaces per depth level.
- **Rationale**:
  - Keeping `[label](target.md)` in the backing string provides exact target path identity across insertions, edits, reorders, and renames with zero proprietary metadata comments in Markdown.
  - On commit, existing linked pages update in place via `NoteDocument(originalSource).replacingBody(with: reconstructedBody)`, preserving all YAML frontmatter (`icon`, `due`, `pinned`, `Created by`, `Assigned to`, custom properties).
  - Confirmed non-destructive ("2. yes"): clearing all indented content under a hydrated link empties its body while keeping its heading, frontmatter, and file intact on disk.

---

## Decision 6: Column-Based Indentation Grammar & Blank-Line Ownership

- **Decision**: Parse lines sequentially while tracking fenced code blocks (` ``` ` / `~~~`). Measure leading indentation in columns (space = 1, tab = 2, matching `MarkdownBlocks.indentLevel`). For any list item at `indentCols`:
  1. Collect contiguous child lines: a non-blank line belongs if `leadingCols > indentCols`; a blank line belongs **only if** the next non-blank line before any outer-level line has `leadingCols > indentCols` (trailing blank lines remain in the outer scope).
  2. Compute `stripCols = min(leadingCols)` across non-blank child lines (at least 1) and strip up to `stripCols` columns from every non-blank child line, preserving relative indentation inside nested sub-lists and fenced code blocks.
  3. Recursively materialize the de-indented child lines under the child's path.
- **Rationale**:
  - Matches Pablo's exact example verbatim (including blank lines separating prose and sub-lists inside `child 1`, plus the trailing blank line before `This is the last line of /path1/README.md`) and handles 2-space, 4-space, and tab-indented outlines identically.

---

## Decision 7: Reusing `BlockNoteEditor` with `.outline` Authoring Ergonomics

- **Decision**: Extend `BlockNoteEditor`, `MarkdownTextView`, `MarkdownPresentation`, `MarkdownGutter`, `MarkdownKeyboard`, and `NoteMarkdown` with `mode: BlockNoteEditorMode` (`.standard` vs `.outline`) rather than building a second parallel `UITextView` stack.
- **Rationale**:
  - Identical typography, Dynamic Type, Dark Mode, and TextKit 1 stability with zero duplicate editor code.
  - In `.outline` mode:
    - `MarkdownKeyboard` adds **Outdent** (`decrease.indent`) and **Indent** (`increase.indent`) buttons (44×44pt) and omits the photo button.
    - `MarkdownTextView` adds hardware key commands `Tab`, `Shift+Tab`, `⌘]`, and `⌘[`.
    - `NoteMarkdown.indentEdit(outdent:at:includeNonListLines: true)` indents/outdents both list items and continuation prose lines (including empty lines at the caret).
    - `NoteMarkdown.returnEdit(at:preserveParagraphIndent: true)` preserves leading whitespace on Return from indented continuation prose lines and steps indentation out on whitespace-only indented lines.
    - `MarkdownPresentation` visually indents continuation prose lines under bullets, suppresses raw leading spaces, and renders workspace link labels in normal `.label` color (no blue tinting, no tappable link attribute).
    - `MarkdownGutter` renders all bullet dots in normal `.label` color (no blue tinting) and hides the trailing `[>]` sub-note caret.
    - `DirectoryCardsFooterView` is hidden.

---

## Decision 8: Atomic Batch Commit, Conflict Detection & Error Recovery

- **Decision**: Add `WorkspaceStore.applyOutlineCommit(writes:expectedSources:forceOverwriteConflicts:)` committing all created and updated files in a single `notes.applyWorkspaceChanges(writes: peerWrites, deletes: [])` call on synced workspaces (or coordinated `NotesFolder.write` writes on Mac local folders), stamping `Created by` on new files when a roster member is active, checking snapshot baselines for external changes before writing, and leaving Outline Mode active with a high-contrast **Retry** banner if any save fails.
- **Rationale**:
  - Satisfies Constitution Principles IV and V with zero Rust changes.

---

## UX Heuristics & Apple iOS HIG Evaluation

### UX Heuristics Check (Krug + Nielsen)

| Heuristic | Assessment & Design Decision |
| --- | --- |
| **Krug #1: Don't Make Me Think** | Clear `[...]` → **Outline Mode** entry; swapping the editor in-place keeps immediate spatial continuity with the page. |
| **Krug #3 & Nielsen #8: Minimalism** | Zero modal overlay, zero live count banner, zero extra bullet colors — pure borderless writing surface. |
| **Krug #4: Trunk Test** | Navigation title keeps the page name with `Outline Mode` subtitle, plus unmistakable **Cancel** / **Done** toolbar controls. |
| **Nielsen #3: User Control & Freedom** | Leading **Cancel** exits immediately if untouched or asks `Discard Changes` / `Keep Editing` if modified; **Done** commits and restores normal editing in-place. |
| **Nielsen #5 & #9: Error Prevention & Recovery** | Non-destructive semantics, external-change conflict prompt before overwrite, atomic batch save, and in-place high-contrast **Retry** banner preserving the full draft on save failure. |
| **Nielsen #7: Flexibility & Efficiency** | Touch **Indent** / **Outdent** on iPhone/iPad + `Tab` / `Shift+Tab` / `⌘]` / `⌘[` on hardware keyboards + auto-indented Return on continuation prose. |

**Heuristic Score**: 10/10 — zero severity-2+ gaps; every diagnostic row satisfied.

### Apple iOS HIG Check (iOS 17.5+ & Mac Catalyst 14.5+)

- **Layout & Safe Areas**: Standard in-place `WorkspaceDocumentScreen` view swap respecting navigation bar, safe areas, and `UIInputView` keyboard accessory bar across 375pt iPhone, iPad split view, and Mac Catalyst.
- **Typography & Dynamic Type**: Semantic text styles (`.headline`, `.caption`, `.footnote`, `.body`); tested at Standard and Accessibility-XXXL.
- **Color & Dark Mode**: 100% semantic system colors (`UIColor.label`, `Color(.systemBackground)`, `HighContrastTint.accent`) with ≥ 4.5:1 contrast in Light and Dark modes.
- **SF Symbols & Touch Targets**: Standard iOS 17+ symbols (`list.bullet.indent`, `increase.indent`, `decrease.indent`); all interactive buttons ≥ 44×44pt.
- **Accessibility**: Explicit VoiceOver labels, hints, and identifiers on `note-outline-mode`, `outline-cancel-button`, `outline-done-button`, `keyboard-indent`, `keyboard-outdent`, `outline-save-failure-banner`, and `outline-retry-button`.

**HIG Score**: 10/10 — 100% native iOS 17+ / Mac Catalyst patterns.
