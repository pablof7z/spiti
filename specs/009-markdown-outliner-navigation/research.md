# Research & Architectural Decisions: Markdown Outliner & Workflowy-Style Child Expansion

**Feature**: `specs/009-markdown-outliner-navigation`  
**Date**: 2026-12-06

## 1. Borderless Markdown Outliner Canvas vs. Single `UITextView` vs. Native List Layout

- **Decision**: Replace `UICollectionLayoutListConfiguration` (and its list-cell chrome, separators, and swipe actions) with a plain vertical self-sizing `UICollectionViewCompositionalLayout` (no list configuration, transparent cell backgrounds, natural Markdown spacing) driving `OutlineNode` cells, backed by native `UICollectionViewDragDelegate` and `UICollectionViewDropDelegate`.
- **Rationale**:
  - Eliminates every visual and behavioral artifact of native iOS list views (no separators, no swipe pills, no swiped-row cards, no list selection boxes on prose).
  - Each `OutlineNode` cleanly owns its `(ownerPath, blockIndex)` pair, so recursive inline expansion across 3+ `.md` files routes edits directly to the owning file's Loro CRDT without cross-file text-buffer splicing bugs.
  - Native `UICollectionView` drag-and-drop works reliably on both iPhone touch and Mac ("Designed for iPad") pointer, with clean subtree reordering inside the owning file.
- **Alternatives considered**:
  - *Single `UITextView` (`MarkdownTextView`)*: Cannot cleanly host live-editable multi-file transclusions (where adjacent lines belong to separate `.md` CRDT files) or native subtree drag-and-drop without fragile TextKit hacks.
  - *Retaining `UICollectionLayoutListConfiguration`*: Explicitly rejected by the project owner after testing on iPhone and Mac.

## 2. Per-Device Expansion State Persistence

- **Decision**: Persist expanded `(parentPath, childPath)` pairs locally per device via `ExpansionStateStore` backed by `UserDefaults` (using the review-scoped `UserDefaults` suite during UI Review runs, matching `HouseholdNotesApp.preferences`).
- **Rationale**:
  - Confirmed explicitly by the project owner ("keep per-device").
  - Keeps shared `.md` files completely free of app-specific frontmatter metadata in Obsidian and prevents one household member expanding/collapsing a branch from mutating another member's open view.
  - Avoids extending `NoteDocument` YAML frontmatter with array types.

## 3. Inline Child Title & Empty-Child Ergonomics

- **Decision**: When expanding a linked child `.md` file inline beneath a parent bullet (`* [grandchild](child/grandchild.md)`):
  - If the child file's first non-empty block is a heading whose text matches the parent link label (case-insensitive), suppress repeating that redundant heading line in the inline projection so the tree reads cleanly like Workflowy (`• grandchild` → `• another level`), while still showing the full heading when zooming directly into `child/grandchild.md`.
  - If the child file does not exist yet or is empty, render a single editable placeholder bullet owned by the child path so the user can immediately type items into the expanded branch (creating the file on first edit; discarding cleanly if left empty).
  - Track the active ancestor path set during recursive projection so cycles (`A → B → A`) stop cleanly and show a subtle `"Already shown above"` cue.

## 4. Non-Swipe Linked-Note Promotion & Navigation Controls

- **Decision**: Remove all swipe actions and provide clean touch + pointer controls:
  - **Expand/collapse inline**: Subtle leading disclosure chevron (`chevron.right` / `chevron.down`) on linked list items.
  - **Open/zoom linked note**: Tap the link label (styled subtly with interactive tint + link affordance) on linked items.
  - **Promote unlinked item to linked note**: Dedicated `Create linked note` button on `MarkdownKeyboard` (when editing any unlinked list item) AND native `UIContextMenuConfiguration` (long-press on iPhone, right-click on Mac) offering **Create linked note**, **Expand as linked note**, **Move up**, **Move down** (and on linked items: **Open note**, **Expand / Collapse**, **Edit label**, **Move up**, **Move down**).
  - **Indent / Outdent**: Added to `MarkdownKeyboard` (and hardware `Tab` / `Shift+Tab` / `Cmd+]` / `Cmd+[`) so plain nested Markdown lists are effortless on both iPhone and Mac.

## 5. `README.md` Auto-Linking & Multi-Peer Deduplication

- **Decision**: Replace `unlinkedEntries` UI rendering with deterministic, idempotent `WorkspaceStore.reconcileDirectoryLinks(for:)` backed by pure `MarkdownBlocks.reconcileLinks(in:sourcePath:missingTargets:)`.
- **Rationale**:
  - First pass scans all list-item links in the document, resolves each to a normalized workspace path, and removes any duplicate list-item link lines targeting an already-linked workspace path (keeping the first occurrence)—automatically healing duplicate bullets if two offline peers both appended the same file before merging in Loro.
  - Second pass appends `- [Title](relative/path.md)` for each unlinked direct sibling `.md` file or note-bearing subdirectory (respecting Option A leaf companion directories) at the end of the last top-level bullet list (or appending a new bullet list if none exists).
  - Only writes when the body actually changes (and never creates an empty `README.md` when no unlinked files exist).
