# Tasks: Anchored Virtual Inline Plugin Blocks

**Input**: Design documents from `/specs/068-anchored-inline-plugin-blocks/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/spiti-plugin-kit-anchored-blocks.swift`, `quickstart.md`

**Tests**: Unit and mounted `UIHostingController` runtime hierarchy/interaction tests are explicitly required by `spec.md` (SC-001–SC-004), `plan.md` (Native UI Platform Commitments), and `quickstart.md`, and are included per user story.

**Organization**: Tasks are grouped by user story (`US1`, `US2`, `US3`) to enable independent implementation and verification of each increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: Which user story this task belongs to (`US1`, `US2`, `US3`; omitted in Setup, Foundational, and Polish phases)
- Every task includes exact repository-relative file paths.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish the isolated workspace and verify baseline guardrails before modifying Swift sources.

- [X] T001 Verify clean baseline guardrails by running `python3 apps/ios/scripts/check-ios-guardrails.py` from repository root and inspecting line-ceiling slack on `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift`, `apps/ios/Spiti/Plugins/SpitiPluginHost.swift`, `apps/ios/Spiti/MarkdownProseParser.swift`, `apps/ios/Spiti/SegmentedProseTextView.swift`, `apps/ios/Spiti/SegmentedEditorSession.swift`, and `apps/ios/Spiti/SegmentedNoteEditor.swift`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core SDK contract, shared host cache, CommonMark AST extraction, and unified `PluginBlockShell` that all user stories depend on.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T002 [P] Create `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PluginAnchoredBlocks.swift` implementing `PluginBlockFocusActions` (`data-model.md`: `PluginBlockFocusActions.claimFocus`, `PluginBlockFocusActions.releaseFocus`, `PluginBlockFocusActions.exitFocus`, `PluginBlockFocusActions.requestBlockSelection`), `PluginAnchoredBlock` (`data-model.md`: `PluginAnchoredBlock.id`, `PluginAnchoredBlock.utf16SourceRange`, `PluginAnchoredBlock.sortOrder`, `PluginAnchoredBlock.contentVersion`, `PluginAnchoredBlock.acceptsFocus`), `PluginAnchoredBlockInput` (`data-model.md`: `PluginAnchoredBlockInput.blockID`, `PluginAnchoredBlockInput.noteLogicalPath`, `PluginAnchoredBlockInput.utf16SourceRange`, `PluginAnchoredBlockInput.contentVersion`, `PluginAnchoredBlockInput.isSelected`, `PluginAnchoredBlockInput.isFocused`, `PluginAnchoredBlockInput.allowsEditing`, `PluginAnchoredBlockInput.focusRequest`), `PluginAnchoredBlockHost` (`data-model.md`: `PluginAnchoredBlockHost.invalidate(logicalPath:)`, `PluginAnchoredBlockHost.focus(blockID:logicalPath:)`), and `PluginAnchoredBlockProviding` per `contracts/spiti-plugin-kit-anchored-blocks.swift`
- [X] T003 Update `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift` so `PluginBlockActions` embeds `PluginBlockActions.focus` (`PluginBlockFocusActions`) alongside `PluginBlockActions.updateSource` (`data-model.md`: `PluginBlockActions.updateSource`, `PluginBlockActions.focus`), keeping `PluginEditorHost` unchanged and net-shrinking `SpitiPlugin.swift`
- [X] T004 [P] Create `apps/ios/Spiti/Plugins/ScopedPluginCache.swift` implementing generic non-`@Published` `ScopedPluginCache<Value>` (`data-model.md`: `ScopedPluginCache.invalidatedSubject`, `ScopedPluginCache.entries`, `ScopedPluginCache.revisionsByPath`, `ScopedPluginCache.wildcardRevision`) with separate silent eviction (`clearEntry(for:)`, `clearEntries()`) and reactive invalidation (`invalidate(for:allocateRevision:)`)
- [X] T005 [P] Extract `PreparedMarkdown` and add `MarkdownProseSliceContext(fullProseText:sliceRange:)` and `topLevelBlockRanges(in:)` into `apps/ios/Spiti/MarkdownProseBlockBoundaries.swift`, updating `apps/ios/Spiti/MarkdownProseParser.swift` to use the extracted internal `PreparedMarkdown` (net-shrinking `MarkdownProseParser.swift`)
- [X] T006 Update `apps/ios/Spiti/Plugins/SpitiPluginHost.swift` to replace the four raw decoration cache/revision/subject stored properties with `editorDecorationsCache` and `anchoredBlocksCache` (`ScopedPluginCache`), wiring silent `clearEntry(for:)` / `clearEntries()` on ordinary local typing saves (`recordNoteContentChanges(..., invalidateEditorPresentations: false)`) and reactive `invalidate(for:allocateRevision:)` on `bumpBlockHostRevision`, `notifyScopedNoteDataMutation`, `emitWildcardNoteDataChange`, and `recordNoteContentChanges` / `recordWildcardNoteContentChange` with `invalidateEditorPresentations: true` (depends on T004)
- [X] T007 [P] Create `apps/ios/Spiti/Plugins/SpitiPluginHost+AnchoredBlocks.swift` defining `HostAnchoredBlock` (`Equatable`, `Hashable`, `Identifiable`; `data-model.md`: `HostAnchoredBlock.id`, `HostAnchoredBlock.block`), `makeAnchoredBlockHost(for:)` binding `plugin.pluginID` at the host boundary, `anchoredBlocks(for:)`, `makeAnchoredBlockView(for:input:actions:)`, and `invalidateAnchoredBlocks(for:)`, and wire `onAnchoredBlockHostAttached(_:context:)` from `SpitiPluginHost.attach(store:)` / `applyHostSnapshot` / local-config reload (depends on T002, T006)
- [X] T008 [P] Extract `PluginBlockCallbackBox`, `PluginBlockBoxRegistry`, and `PluginBlockShell` from `apps/ios/Spiti/SegmentedNoteEditor.swift` into `apps/ios/Spiti/PluginBlockShell.swift`, generalizing them to `PluginBlockTarget` (`.fenced(UUID)` | `.virtual(PluginScopedID)`), `PluginBlockShellInput` (`.fenced(PluginBlockInput)` | `.anchored(pluginID: String, input: PluginAnchoredBlockInput)`), and shared `focusActions` / `fencedActions` (depends on T002, T003)

**Checkpoint**: SDK contract, `ScopedPluginCache`, `PreparedMarkdown` boundary helper, and unified `PluginBlockShell` are ready — user story implementation can begin.

---

## Phase 3: User Story 1 - Non-Destructive Inline Plugin Blocks at UTF-16 Anchors (Priority: P1) 🎯 MVP

**Goal**: Split prose visually at CommonMark-exact top-level block boundaries and render anchored virtual plugin blocks inline inside `PluginBlockShell` with zero Markdown mutation and full cross-slice CommonMark reference-link fidelity.

**Independent Test**: Mount `SegmentedNoteEditor` with a synthetic `PluginAnchoredBlockProviding` plugin anchored to paragraph 1 of a multi-paragraph note (including frontmatter, a fenced code block with blank lines, a blockquote-nested code fence, and a cross-slice reference link `[label][ref]`). Verify the virtual block mounts between paragraph 1 and paragraph 2, both `UITextView` slices render accurately (including the cross-slice reference link), and the persisted Markdown string is byte-identical before, during, and after the virtual block appears, updates, or disappears.

### Implementation for User Story 1

- [X] T009 [P] [US1] Create `apps/ios/Spiti/SegmentedProseSlicing.swift` implementing `ProseSliceID` (`data-model.md`: `ProseSliceID.blockID`, `ProseSliceID.sliceIndex`), `ProseSliceSpan` (`data-model.md`: `ProseSliceSpan.range`, `ProseSliceSpan.separatorAfter`), `ProseSliceLayout` (`data-model.md`: `ProseSliceLayout.slices`), `ProseSliceItem` (`data-model.md`: `ProseSliceItem.id`, `ProseSliceItem.blockIndex`, `ProseSliceItem.sliceCount`, `ProseSliceItem.rangeInBlock`), `BodyAnchoredBlock`, `ProseParagraphSplitter.enclosingBoundaryUTF16(in:after:)` (deriving boundaries exclusively from `MarkdownProseBlockBoundaries.topLevelBlockRanges(in:)` with trailing-newline `upperBound - 1` and blank-line snapping rules), and body-relative ID-keyed `EditorDisplayProjection.project(blocks:sourceRange:anchoredBlocks:proseSliceOverrides:columnCount:resolveAssetPath:)` projecting every `.prose` block exclusively as `.proseSlice` (depends on T005, T007)
- [X] T010 [US1] Create `apps/ios/Spiti/EditorProjectionController.swift` owning `anchoredBlocks`, `bodySourceOffsetUTF16`, live `@ObservationIgnored` `proseSliceLayoutsByBlockID`, full-note-to-body UTF-16 translation in `syncAnchoredBlocks`, focused-prose internal slice freezing until blur, O(1)-cached `EditorDisplayLayout` keyed by `(structureRevision, projectionRevision, galleryColumnCount)`, and scoped `proseReferenceContextDidChange` (`PassthroughSubject<UUID, Never>`) emitted only when a split prose block's CommonMark link-reference-definition signature changes (depends on T009)
- [X] T011 [US1] Update `apps/ios/Spiti/MarkdownProseParser.swift` so `MarkdownProseStyler.style` accepts optional `MarkdownProseSliceContext`, parses `fullProseText` via `PreparedMarkdown`, walks top-level nodes intersecting `sliceRange`, and rebases all `NSRange`s into slice-local coordinates (preserving cross-slice reference link definitions) (depends on T005)
- [X] T012 [US1] Update `apps/ios/Spiti/SegmentedProseTextView.swift` (keeping non-comment code lines ≤ 3,538 by extracting small pure helper(s) into `MarkdownProseBlockBoundaries.swift` if needed) to thread optional `sliceContextProvider` into `MarkdownProseStyler.style` and subscribe `Coordinator` to `proseReferenceContextDidChange` (for `sliceCount > 1` only, ignoring self-edits) so sibling slices restyle in-place when a reference link definition changes (depends on T010, T011)
- [X] T013 [US1] Update `apps/ios/Spiti/SegmentedEditorSession.swift` (net-shrunk) and create `apps/ios/Spiti/SegmentedEditorSession+AnchoredBlocks.swift` to hold `@ObservationIgnored let projectionController = EditorProjectionController()` and `private var projectionRevision: Int = 0`, delegate cached `displayLayout`, and implement `syncAnchoredBlocks`, `proseSliceText(for:)`, `proseSliceContext(for:)`, and `updateProseSlice(for:text:)` mutating `_parsed.blocks` and `projectionController.applyInPlaceSliceEdit` with zero observation bumps (depends on T010)
- [X] T014 [US1] Update `apps/ios/Spiti/SegmentedNoteEditor.swift` (net-shrunk) to observe `store.pluginHost.anchoredBlocksCache.invalidatedSubject`, call `session.syncAnchoredBlocks(anchoredBlocks, bodySourceOffsetUTF16: bodySourceOffsetUTF16)` (passing `[]` for drafts), render `.proseSlice` as the sole prose path (clamping `pluginDecorations`, `anchorMeasurementRanges`, `liveMarkers`, `liveHighlights`, and selection coordinates to each slice's UTF-16 range; keeping `isLeadingDocumentProse` on `blockIndex == 0 && sliceIndex == 0`; keying `proseBlockFrames`, `proseLocalAnchorRects`, and `proseFocusTokens` by `ProseSliceID`), and render `.virtualPluginBlock` through `PluginBlockShell` (depends on T008, T012, T013)

### Tests for User Story 1

- [X] T015 [P] [US1] Create `apps/ios/SpitiTests/AnchoredPluginBlocksTests.swift` with unit tests covering `ProseParagraphSplitter` (multi-paragraph splits, fenced code blocks with blank lines, blockquote-nested code fences `> ```...`, trailing-newline `upperBound - 1`, empty point anchors on blank lines, frontmatter offset clamping, non-prose block anchors, deterministic tie-breaking, unpersisted empty prose blocks, bit-exact Markdown round-trip), cross-slice CommonMark reference-link rendering & live reference-definition restyle signal, and a mounted `UIHostingController` runtime hierarchy test asserting two real `UITextView` instances + `PluginBlockShell` SwiftUI `Button` accessibility interaction with zero Markdown mutation (depends on T014)

**Checkpoint**: User Story 1 is independently functional and verifiable (MVP complete).

---

## Phase 4: User Story 2 - Unified Keyboard Navigation, Focus, and Editing Across Virtual Blocks (Priority: P1)

**Goal**: Unify directional arrow navigation, interactive focus (`PluginBlockFocusRequest`), Escape, `Cmd+Z`/`Cmd+Shift+Z`, non-destructive virtual block selection, cross-slice Backspace/Forward Delete, and Undo/Redo across fenced and virtual plugin blocks.

**Independent Test**: Drive `SegmentedEditorNavigation`, `SegmentedEditorSession`, and `EditorCommandResponderUIView` across a multi-paragraph note split by interactive (`acceptsFocus == true`) and non-interactive (`acceptsFocus == false`) virtual blocks, verifying every transition and Undo/Redo step without deleting virtual blocks or trapping the cursor.

### Implementation for User Story 2

- [X] T016 [US2] Update `apps/ios/Spiti/SegmentedEditorNavigation.swift` to define `PluginBlockTarget` (`.fenced(UUID)` | `.virtual(PluginScopedID)`), `EditorDisplayItemID` (`data-model.md`: `EditorDisplayItemID`), `EditorDisplayItem` (`.proseSlice`, `.block` without `.prose`, `.imageGallery`, `.virtualPluginBlock`), and update `EditorSelection` (`data-model.md`: `EditorSelection`) to `.prose(ProseSliceID)`, `.pluginBlockFocus(PluginBlockTarget)`, and `.virtualPluginBlock(PluginScopedID)`, stepping `SegmentedEditorNavigation` over `EditorDisplayLayout` with no `GapCursor` between prose slices and virtual blocks or between virtual blocks (depends on T009)
- [X] T017 [US2] Move `focusPluginBlock`, `claimPluginBlockFocus`, `releasePluginBlockFocus`, `exitPluginBlockFocus`, and `updatePluginBlockSource` from `apps/ios/Spiti/SegmentedEditorSession.swift` into `apps/ios/Spiti/SegmentedEditorSession+AnchoredBlocks.swift`, generalizing them to `PluginBlockTarget`, adding `selectVirtualPluginBlock(_:)`, non-destructive no-op Backspace/Delete on `.virtualPluginBlock`, cross-slice `handleProseBackspaceAtStart` / `handleProseForwardDeleteAtEnd` (joining adjacent slices with a normal `"Delete"` Undo step), focused-prose blur re-slicing in `resegmentAfterProseBlur`, and `UndoSelection.prose(blockIndex:range:)` slice mapping on Undo/Redo (depends on T013, T016)
- [X] T018 [US2] Wire `SegmentedNoteEditor.swift` `SegmentedProseTextView` callbacks (`onArrowUpAtStart`, `onArrowDownAtEnd`, `onBackspaceAtStart`, `onForwardDeleteAtEnd`, `onSpawnChecklist`, `onInsertAttachments`) and `PluginBlockShell` callback boxes for `.virtualPluginBlock` to the unified `ProseSliceID` and `PluginBlockTarget` session methods (depends on T014, T017)

### Tests for User Story 2

- [X] T019 [P] [US2] Add navigation, focus, editing, typing-hot-path, and Undo/Redo tests to `apps/ios/SpitiTests/AnchoredPluginBlocksTests.swift` verifying directional Up/Down entry/exit, `claimFocus`/`releaseFocus`/`exitFocus`/`requestBlockSelection`, Escape to `.virtualPluginBlock`, `Cmd+Z`/`Cmd+Shift+Z`, non-destructive Backspace/Delete on `.virtualPluginBlock`, cross-slice Backspace/Forward Delete, zero `parsedStructureRevision`/`projectionRevision` bumps on `updateProseSlice`, focused-prose freeze until blur, and Undo/Redo after virtual block arrival/removal (depends on T018)
- [X] T020 [P] [US2] Migrate existing `EditorSelection.prose` / `.pluginBlockFocus` call sites in `apps/ios/SpitiTests/SegmentedEditorTests.swift` to `ProseSliceID` and `PluginBlockTarget` (depends on T016, T017)

**Checkpoint**: User Stories 1 and 2 both pass independently with full keyboard, focus, editing, and Undo/Redo fidelity.

---

## Phase 5: User Story 3 - Programmatic Focus & Scoped Invalidation from Plugins (Priority: P2)

**Goal**: Allow plugins to invalidate only their own anchored blocks for a single logical path and programmatically scroll to and focus one of their own anchored blocks via host-bound `PluginAnchoredBlockHost` without exposing `PluginScopedID` or causing cross-plugin spoofing.

**Independent Test**: Register two mock `PluginAnchoredBlockProviding` plugins in `SpitiPluginHost`, verify `hostA.invalidate(logicalPath: "/notes/a")` only bumps `/notes/a`'s `anchoredBlocksCache` revision (leaving `/notes/b` and `editorDecorationsCache` untouched), verify ordinary local typing saves (`recordNoteContentChanges(..., invalidateEditorPresentations: false)`) evict cache entries without emitting on `anchoredBlocksCache.invalidatedSubject`, and verify `hostA.focus(blockID: "q1", logicalPath: path)` dispatches `.focusAnchoredBlock(PluginScopedID(pluginID: "a", id: "q1"))` to the matching editor pane.

### Implementation for User Story 3

- [X] T021 [US3] Add `.focusAnchoredBlock(PluginScopedID)` to `SpitiPluginHost.EditorPaneCommand` in `apps/ios/Spiti/Plugins/SpitiPluginHost.swift` and wire `PluginAnchoredBlockHost.focus(blockID:logicalPath:)` in `apps/ios/Spiti/Plugins/SpitiPluginHost+AnchoredBlocks.swift` to scope `(pluginID, blockID)` into `PluginScopedID` and dispatch `.focusAnchoredBlock` to the matching pane (depends on T007)
- [X] T022 [US3] Handle `.focusAnchoredBlock(let scopedID)` in `registerPluginEditorHandlers` inside `apps/ios/Spiti/SegmentedNoteEditor.swift`, scrolling to `EditorDisplayItemID.virtualPluginBlock(scopedID)` and focusing it via `session.focusPluginBlock(target: .virtual(scopedID), edge: .start)` when `acceptsFocus && allowsEditing` or `session.selectVirtualPluginBlock(scopedID)` otherwise (depends on T017, T021)

### Tests for User Story 3

- [X] T023 [P] [US3] Add host-bound invalidation, silent-eviction-on-local-save, and programmatic focus tests to `apps/ios/SpitiTests/AnchoredPluginBlocksTests.swift` verifying plugin-ID scoping, zero cross-plugin focus spoofing, independent `editorDecorationsCache` vs `anchoredBlocksCache` invalidation, and zero `invalidatedSubject` emission on local typing saves (depends on T022)
- [X] T024 [P] [US3] Migrate `PluginBlockActions` (`focus:`) and `editorDecorationsInvalidatedSubject` (`editorDecorationsCache.invalidatedSubject`) call sites in `apps/ios/SpitiTests/PluginHostTests.swift` (depends on T003, T006)

**Checkpoint**: All three user stories are independently functional and tested.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Regenerate Xcode project, run static guardrails, execute targeted XCTest suites, and sync Spiti+ architecture note.

- [X] T025 Regenerate `apps/ios/Spiti.xcodeproj` from `apps/ios/project.yml` via `xcodegen generate --spec apps/ios/project.yml` so all new Swift source and test files are registered cleanly
- [X] T026 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and verify 0 violations across all guardrails (including `swift-file-line-ceiling`, `no-new-published-workspace-store-property`, `no-published-high-freq-plugin-host`, `pbxproj` sync, and effect-dependency graph)
- [X] T027 Run quickstart validation via `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:SpitiTests/AnchoredPluginBlocksTests -only-testing:SpitiTests/PluginHostTests -only-testing:SpitiTests/SegmentedEditorTests` and verify all tests pass with zero failures
- [X] T028 Update `/projects/spiti/work/architecture/plugins/anchored-inline-plugin-blocks/architecture` in Spiti+ (`-g personal`) if any final implementation details diverged from plan and run `python3 ~/.agents/skills/review-docs/scripts/lint-work-board.py projects/spiti/work/architecture/plugins/anchored-inline-plugin-blocks`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: Starts immediately (`T001`).
- **Phase 2 (Foundational)**: Depends on Phase 1; blocks all user stories (`T002`–`T008`).
- **Phase 3 (US1 — P1 MVP)**: Depends on Phase 2 (`T009`–`T015`).
- **Phase 4 (US2 — P1)**: Depends on `T009`, `T013`, `T014` from US1 (`T016`–`T020`).
- **Phase 5 (US3 — P2)**: Depends on `T007` (Foundational) and `T017` (US2 focus method) (`T021`–`T024`).
- **Phase 6 (Polish & Verification)**: Depends on Phases 3–5 (`T025`–`T028`).

### Parallel Opportunities

- **Phase 2**: `T002`, `T004`, `T005` touch disjoint files (`PluginAnchoredBlocks.swift`, `ScopedPluginCache.swift`, `MarkdownProseBlockBoundaries.swift`) and can execute in parallel; after `T002`/`T003`/`T006`, `T007` and `T008` run in parallel.
- **Phase 3 (US1)**: `T009` and `T011` can run in parallel once `T005` completes.
- **Phase 4 (US2)**: `T019` and `T020` (tests) can run in parallel once `T018` completes.
- **Phase 5 (US3)**: `T023` and `T024` (tests) can run in parallel once `T022` completes.

### Parallel Example: Phase 2 Foundational

```text
Parallel wave A:
- T002: apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PluginAnchoredBlocks.swift
- T004: apps/ios/Spiti/Plugins/ScopedPluginCache.swift
- T005: apps/ios/Spiti/MarkdownProseBlockBoundaries.swift + MarkdownProseParser.swift

Parallel wave B (after wave A + T003 + T006):
- T007: apps/ios/Spiti/Plugins/SpitiPluginHost+AnchoredBlocks.swift
- T008: apps/ios/Spiti/PluginBlockShell.swift
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1 (Setup) + Phase 2 (Foundational).
2. Complete Phase 3 (US1: `T009`–`T015`).
3. Regenerate Xcode project and run `AnchoredPluginBlocksTests` to validate non-destructive inline rendering, CommonMark-exact splitting, and cross-slice reference links before wiring full keyboard navigation.

### Incremental Delivery

1. Phase 1 + Phase 2 -> Shared SDK, cache, AST boundary helper, and unified `PluginBlockShell` ready.
2. Phase 3 (US1) -> Non-destructive inline rendering at UTF-16 anchors verified (MVP).
3. Phase 4 (US2) -> Unified keyboard navigation, focus, cross-slice editing, and Undo/Redo verified.
4. Phase 5 (US3) -> Plugin-bound `PluginAnchoredBlockHost` invalidation and programmatic focus verified.
5. Phase 6 -> `xcodegen`, `check-ios-guardrails.py`, and full `tools/xcode-verify` suite pass.
