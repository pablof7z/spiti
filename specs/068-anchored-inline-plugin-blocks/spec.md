# Feature Specification: Anchored Virtual Inline Plugin Blocks

**Feature Branch**: `068-anchored-inline-plugin-blocks`

**Created**: 2026-12-28

**Status**: Draft

**Input**: Spiti+ work item `/projects/spiti/work/architecture/plugins/anchored-inline-plugin-blocks` and verified Rev 2 architecture (`/projects/spiti/work/architecture/plugins/anchored-inline-plugin-blocks/architecture`).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Non-Destructive Inline Plugin Blocks at UTF-16 Anchors (Priority: P1)

A household member opens a Spiti+ note that has plugin-provided virtual blocks anchored to specific passages (for example, an agent-asked Pad question anchored to a sentence in paragraph 1). Spiti+ splits the prose visually after the enclosing paragraph or block boundary and renders the interactive plugin block directly inline in the editor flow inside `PluginBlockShell` — without inserting any fenced code blocks or markup into the note's Markdown.

**Why this priority**: This is the foundational capability that unblocks first-class inline Pad questions and any future non-destructive inline plugin UI across iPhone, narrow split panes, and Mac where a trailing margin rail does not fit.

**Independent Test**: Mount `SegmentedNoteEditor` with a test plugin conforming to `PluginAnchoredBlockProviding` returning a virtual block anchored to paragraph 1 of a multi-paragraph note. Verify the virtual block renders between paragraph 1 and paragraph 2, works on narrow viewports (no margin rail), and the persisted Markdown string is byte-identical before, during, and after the virtual block appears, updates, or disappears.

**Acceptance Scenarios**:

1. **Given** a note with three paragraphs separated by blank lines and a plugin providing an anchored block whose `utf16SourceRange` falls in paragraph 1, **When** the note is rendered, **Then** the virtual block appears inline between paragraph 1 and paragraph 2 while the underlying Markdown remains untouched.
2. **Given** a note with YAML frontmatter (`bodySourceOffsetUTF16 > 0`) and an anchored block using full-note UTF-16 coordinates (matching `PluginEditorDecoration.utf16SourceRange`), **When** the note is rendered or frontmatter changes, **Then** the virtual block resolves to the exact enclosing paragraph/block in the body.
3. **Given** a virtual block anchored inside a fenced code block (e.g. `` ```swift ... ``` `` containing blank lines), **When** prose is projected, **Then** the fenced code block is never split mid-fence and the virtual block renders immediately after the closing fence line.
4. **Given** a virtual block anchored to a non-prose block (checklist, table, image, fenced block), **When** the note is rendered, **Then** the virtual block renders immediately after that block.
5. **Given** a virtual block appears, changes `contentVersion`, or disappears asynchronously (e.g. via `context.editor.invalidateAnchoredBlocks(for:)`), **When** the editor updates, **Then** the inline block mounts, updates, or unmounts cleanly and the note's Markdown source and undo history remain untouched.

---

### User Story 2 - Unified Keyboard Navigation, Focus, and Editing Across Virtual Blocks (Priority: P1)

While reading or editing a note containing anchored virtual inline blocks, a household member can navigate with Up/Down arrow keys into and out of interactive virtual blocks, press Escape to step back to whole-block selection, use `Cmd+Z`/`Cmd+Shift+Z` to undo/redo document edits, and type or backspace seamlessly in surrounding prose without ever losing focus, corrupting whitespace, or accidentally deleting a virtual block.

**Why this priority**: Interactive inline blocks must behave like first-class native editor blocks without trapping keyboard focus or breaking prose editing and typing latency.

**Independent Test**: Drive `SegmentedEditorSession` and `SegmentedEditorNavigation` across a multi-paragraph note split by an interactive (`acceptsFocus == true`) and a non-interactive (`acceptsFocus == false`) virtual block. Verify Up/Down directional focus entry (`PluginBlockFocusRequest`), `claimFocus`/`exitFocus`/`requestBlockSelection`, Escape, `Cmd+Z`/`Cmd+Shift+Z`, Backspace at start of the slice after a virtual block, Forward Delete at end of the slice before a virtual block, and Backspace/Delete while a virtual block is selected.

**Acceptance Scenarios**:

1. **Given** the caret is at the end of paragraph 1 directly above an anchored block with `acceptsFocus == true`, **When** the user presses Down Arrow, **Then** the editor offers interactive focus with `PluginBlockFocusRequest(edge: .start, token: ...)` and arms host fallback command handling until `claimFocus()` is called.
2. **Given** focus is inside an anchored block, **When** the user presses Escape (or the plugin calls `actions.requestBlockSelection()`), **Then** selection moves to whole-block `.virtualPluginBlock(scopedID)`; pressing Escape again clears selection.
3. **Given** `.virtualPluginBlock(scopedID)` is selected, **When** the user presses Backspace or Forward Delete, **Then** it is a non-destructive no-op and neither Markdown nor the virtual block is deleted.
4. **Given** the caret is at offset 0 of paragraph 2 (immediately below a virtual block that splits a prose block), **When** the user presses Backspace, **Then** paragraph 2 joins onto paragraph 1 (removing the separator with a normal Undoable `"Delete"` edit) without trapping the cursor on the virtual block.
5. **Given** the user is actively typing inside a prose slice, **When** keystrokes arrive or an anchored block invalidates concurrently, **Then** slice ranges update in-place without re-rendering `SegmentedNoteEditor.body`, tearing down the active `UITextView`, or breaking IME composition; internal re-slicing of the focused prose block defers until blur.

---

### User Story 3 - Programmatic Focus & Scoped Invalidation from Plugins (Priority: P2)

A plugin (such as Pad's annotations list or a notification action) can programmatically scroll to and focus one of its anchored virtual blocks via its host-bound `PluginAnchoredBlockHost.focus(blockID:logicalPath:)`, and invalidate only anchored blocks for a single logical path via `PluginAnchoredBlockHost.invalidate(logicalPath:)` without triggering unrelated decoration repaints or workspace-wide reloads.

**Why this priority**: Plugins need targeted invalidation and deep-linking into anchored blocks (e.g. jumping to an unanswered question) with minimal main-actor overhead and strict plugin-ID isolation.

**Independent Test**: Register a mock `PluginAnchoredBlockProviding` plugin in `SpitiPluginHost`, call `host.invalidate(logicalPath: path)` and verify only that path's anchored-block cache revision bumps (and `editorDecorations` is not invalidated), and call `host.focus(blockID: id, logicalPath: path)` to verify the editor pane receives `.focusAnchoredBlock(PluginScopedID(pluginID: plugin.pluginID, id: id))` bound to the calling plugin's ID.

**Acceptance Scenarios**:

1. **Given** a plugin updates its in-memory state for `/notes/a`, **When** it calls `host.invalidate(logicalPath: "/notes/a")`, **Then** only `/notes/a` invalidates its anchored-block cache entry and emits on `anchoredBlocksCache.invalidatedSubject`; `/notes/b` and `editorDecorationsCache` remain cached.
2. **Given** a note is open in the active editor pane with an anchored block `id`, **When** the owning plugin calls `host.focus(blockID: id, logicalPath: path)`, **Then** the host scopes `id` to the calling plugin's `pluginID`, scrolls to that anchored block, and focuses it (or selects it if `acceptsFocus == false` or read-only); a plugin cannot target another plugin's anchored block.

---

### Edge Cases

- **Trailing newline in `utf16SourceRange`**: For a non-empty range `start..<end`, anchor lookup uses `end - 1` so a selection ending on a paragraph's trailing `\n` stays anchored to that paragraph instead of spilling into the next paragraph.
- **Empty point anchor on a blank line**: For `pos..<pos` falling on a blank line between paragraphs, anchor lookup snaps to the preceding paragraph boundary (or first block if before all text).
- **Out-of-bounds / frontmatter anchor**: Offsets `<= bodySourceOffsetUTF16` clamp to body offset `0` (after first block/paragraph); offsets `>= bodyEnd` clamp to the end of the last block.
- **Multiple anchored blocks at the same boundary**: Sorted deterministically by `(utf16SourceRange.upperBound, sortOrder, pluginID, id)` with no `GapCursor` inserted between them.
- **Draft notes**: Unsaved draft notes (`isDraft == true`) pass `anchoredBlocks = []`, matching `editorDecorations`.
- **Unpersisted empty prose blocks**: `EditorDisplayProjection` looks up block ranges by `blockID` (`sourceRange: (UUID) -> NSRange?`) rather than positional indices so unpersisted empty prose blocks never misalign ranges.
- **Read-only mode (`allowsEditing == false`)**: Virtual blocks still render inline and remain interactive (e.g. answering a question), while keyboard focus entry via `acceptsFocus` respects `allowsEditing` identically to fenced plugin blocks.
- **Undo/Redo across virtual block changes**: `UndoSelection.prose(blockIndex:range:)` stores whole-block UTF-16 ranges and maps through the current slice layout on Undo/Redo, remaining valid even if virtual blocks appeared, moved, or disappeared between edit and undo.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `SpitiPluginKit` MUST expose `PluginAnchoredBlockProviding`, `PluginAnchoredBlock`, `PluginAnchoredBlockInput`, host-bound `PluginAnchoredBlockHost`, and shared `PluginBlockFocusActions`, and `PluginBlockActions` MUST embed `focus: PluginBlockFocusActions` (migrating existing callers in the same wave).
- **FR-002**: `SpitiPluginHost` MUST issue a plugin-bound `PluginAnchoredBlockHost` (`invalidate(logicalPath:)` and `focus(blockID:logicalPath:)`) to each `PluginAnchoredBlockProviding` plugin via `onAnchoredBlockHostAttached(_:)` (capturing `plugin.pluginID` at the host boundary), so plugins operate strictly on plugin-local `blockID: String` and can never synthesize or target another plugin's `PluginScopedID`.
- **FR-003**: `SpitiPluginHost` MUST scope plugin-returned anchored blocks into `HostAnchoredBlock` with host-assigned `PluginScopedID(pluginID: plugin.pluginID, id: block.id)` so plugins cannot spoof another plugin's identity.
- **FR-004**: `SpitiPluginHost` MUST cache and invalidate both `editorDecorations` and `anchoredBlocks` through a single shared generic `ScopedPluginCache<Value>` (non-`@Published` `PassthroughSubject<String?, Never>`), separating silent cache-entry eviction (`clearEntry(for:)` on ordinary local typing saves where `invalidateEditorPresentations == false`) from reactive UI wakeups (`invalidate(for:allocateRevision:)` on explicit plugin invalidations, note-data mutations, config changes, and external sync changes).
- **FR-005**: `ProseParagraphSplitter` MUST derive safe prose presentation boundaries directly from the same `swift-markdown` `PreparedMarkdown` top-level block AST used by `MarkdownProseParser`, and `MarkdownProseStyler` MUST preserve whole-prose parse context (`MarkdownProseSliceContext`) projected into slice-local ranges when rendering split slices — so paragraphs, headings, lists, fenced code blocks, quoted fenced code blocks (`> ```...`), and cross-paragraph reference links (`[text][ref]` defined in another slice) render identically to the unsplit prose block.
- **FR-006**: `EditorDisplayProjection` MUST project every `.prose` block exclusively as one or more `.proseSlice` items (`sliceIndex == 0` when unsplit) interleaved with `.virtualPluginBlock` items; `.block(index:block:)` MUST never carry `.prose`.
- **FR-007**: `SegmentedDocument`, `persistedDocument`, `SegmentedDocumentCodec.applyingChanges`, and `UndoSelection` MUST remain 100% pure Markdown and never contain virtual blocks; split prose slices MUST reconstruct the original prose text bit-for-bit (`slices.map { $0.text + $0.separatorAfter }.joined()`).
- **FR-008**: `SegmentedEditorSession` MUST own an `@ObservationIgnored` `EditorProjectionController` that translates full-note coordinates to body-relative offsets at `syncAnchoredBlocks`, freezes the focused prose block's internal slice count until `resegmentAfterProseBlur`, shifts slice ranges in-place during `updateProseSlice` with zero observation invalidation, and O(1)-caches `EditorDisplayLayout`.
- **FR-009**: `SegmentedEditorNavigation` and `PluginBlockShell` MUST unify fenced (`.fenced(UUID)`) and virtual (`.virtual(PluginScopedID)`) plugin blocks under `PluginBlockTarget` with identical directional focus entry, `claimFocus`/`releaseFocus`/`exitFocus`/`requestBlockSelection`, Escape, and `Cmd+Z`/`Cmd+Shift+Z` handling, while keeping `.virtualPluginBlock` non-deletable and preventing `GapCursor` between prose slices and virtual blocks or between virtual blocks.
- **FR-010**: `SegmentedNoteEditor` MUST clamp `pluginDecorations`, `anchorMeasurementRanges`, `liveMarkers`, `liveHighlights`, and selection coordinates to each `.proseSlice`'s UTF-16 range, and key `proseBlockFrames`, `proseLocalAnchorRects`, and `proseFocusTokens` by `ProseSliceID`.

### Key Entities

- **`PluginAnchoredBlock`**: Plugin-supplied descriptor (`id`, `utf16SourceRange`, `sortOrder`, `contentVersion`, `acceptsFocus`) declaring a non-destructive virtual block anchored to a full-note UTF-16 range.
- **`HostAnchoredBlock`**: Host-scoped wrapper pairing `PluginScopedID(pluginID:id:)` with `PluginAnchoredBlock` (`Equatable`).
- **`ProseSliceID` / `ProseSliceSpan` / `ProseSliceItem`**: Projection-layer slice of a `.prose` `SegmentedBlock` preserving exact UTF-16 range and verbatim trailing separator (`\n` / `\n\n`).
- **`PluginBlockTarget`**: Unified identity (`.fenced(UUID)` | `.virtual(PluginScopedID)`) for `PluginBlockShell`, `PluginBlockBoxRegistry`, and `EditorSelection.pluginBlockFocus`.
- **`ScopedPluginCache<Value>`**: Shared non-`@Published` per-path/wildcard revisioned cache for `SpitiPluginHost` editor presentations (`editorDecorations` and `anchoredBlocks`).
- **`EditorProjectionController`**: Non-`@Observable` controller owned by `SegmentedEditorSession` managing anchored-block sync, focused-prose slice freezing, in-place typing range shifts, and O(1) `EditorDisplayLayout` caching.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Markdown source before and after mounting, updating, interacting with, and removing anchored virtual inline blocks is 100% byte-identical across all test cases (including frontmatter, multi-paragraph prose, fenced code blocks, and non-prose blocks).
- **SC-002**: Typing inside a split `.proseSlice` triggers zero `parsedStructureRevision` or `projectionRevision` bumps and zero sibling `PluginBlockShell` re-evaluations.
- **SC-003**: 100% of keyboard navigation transitions (Up/Down entry & exit, Escape to whole-block selection, `Cmd+Z`/`Cmd+Shift+Z`, cross-slice Backspace/Forward Delete, non-destructive Backspace/Delete on selected virtual block) pass automated unit and runtime hierarchy tests on iOS / Mac Catalyst.
- **SC-004**: `python3 apps/ios/scripts/check-ios-guardrails.py` passes with 0 violations, including file-line-ceiling ratchets on `SpitiPlugin.swift`, `SpitiPluginHost.swift`, `SegmentedEditorSession.swift`, and `SegmentedNoteEditor.swift`, and zero new `@Published` properties on `WorkspaceStore` or `SpitiPluginHost`.

## Assumptions

- This feature targets Spiti+ iOS 26 / Mac Catalyst (`apps/ios/SpitiPluginKit` and `apps/ios/Spiti`). Android parity is not targeted in this wave (`android: not-verified`).
- Pad UI redesign (`question-ui-polish`) will consume `PluginAnchoredBlockProviding` in a follow-up wave; this feature delivers the host/SDK primitive verified with synthetic test plugins in `SpitiTests`.
- The UIKit platform constraint documented in `plugin-sdk-workspace-and-blocks/architecture` (that embedded `UITextField`/`UITextView` consumes vertical arrow keys and `Cmd+Z` before SwiftUI `.onKeyPress`) applies identically to virtual blocks and fenced blocks.
