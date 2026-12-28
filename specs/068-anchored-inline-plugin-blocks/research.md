# Research: Anchored Virtual Inline Plugin Blocks

**Feature**: `068-anchored-inline-plugin-blocks`
**Date**: 2026-12-28

## Decision 1: View-Projection Layer vs AST-Level Virtual Blocks

- **Decision**: Keep `SegmentedDocument`, `persistedDocument`, `SegmentedDocumentCodec.applyingChanges`, and `UndoSelection` 100% pure Markdown, and project anchored virtual inline blocks exclusively in `EditorDisplayProjection` / `EditorProjectionController` (splitting `.prose` into `.proseSlice` items interleaved with `.virtualPluginBlock` items).
- **Rationale**: Mirrors proven editor architectures — CodeMirror 6 (`Decoration.widget` with `block: true`), ProseMirror (`Decoration.widget` in `DecorationSet`), and VS Code (`IViewZone`). Placing virtual blocks inside `SegmentedDocument.blocks` would break `applyingChanges` whitespace preservation, invalidate `UndoSelection` `blockIndex` entries whenever async plugin data arrives, and force `persistedDocument` to mutate on non-Markdown state.
- **Alternatives considered**:
  - Inserting `.virtualPluginBlock` directly into `SegmentedDocument.blocks`: rejected because async arrival shifts `UndoSelection` indices and forces lossy prose re-joining during `applyingChanges`.
  - Extending `PluginEditorDecorationStyle` with an `.inlineBlock` case: rejected because a single annotation (e.g. a Pad question) needs *both* a text-layer highlight (`PluginEditorDecoration`) and an editor-flow interactive block (`PluginAnchoredBlock`).

## Decision 2: Separate `PluginAnchoredBlockProviding` Protocol + Host-Bound `PluginAnchoredBlockHost`

- **Decision**: Introduce `PluginAnchoredBlockProviding` as a dedicated opt-in `SpitiUIPlugin` capability protocol, extract `PluginBlockFocusActions` (`claimFocus`, `releaseFocus`, `exitFocus`, `requestBlockSelection`) shared with `PluginBlockActions`, and issue a plugin-bound `PluginAnchoredBlockHost` (`invalidate(logicalPath:)`, `focus(blockID:logicalPath:)`) via `onAnchoredBlockHostAttached(_:)` (matching `PluginMetadataSink` and `PluginSidebarAccessorySink`).
- **Rationale**: Fenced blocks register Markdown fence languages (`registeredFenceLanguages`), feed `SegmentedDocumentCodec.parse`, and support `updateSource` + Markdown deletion. Anchored virtual blocks have no fence language, no Markdown source, and no `updateSource`. Binding `pluginID` inside the host-issued `PluginAnchoredBlockHost` keeps `PluginScopedID` completely opaque inside the host: plugins pass only their local `blockID: String` and cannot synthesize host routing keys or target another plugin's anchored block.
- **Alternatives considered**:
  - Overloading `PluginBlockProviding`: rejected because fenced-only plugins (`MosaicoUIPlugin`) and anchored-only plugins (`PadUIPlugin`) would inherit irrelevant methods and dead `updateSource` closures.
  - Exposing `focusAnchoredBlock(_ key: PluginScopedID, logicalPath:)` on shared `PluginEditorHost`: rejected because `SpitiPluginEditorBridge` has no calling-plugin identity, forcing plugins to construct host routing keys and allowing cross-plugin focus spoofing.

## Decision 3: Shared `ScopedPluginCache<Value>` Separating Cache Freshness from Projection Wakeups

- **Decision**: Extract a generic `ScopedPluginCache<Value>` (non-`@Published` `PassthroughSubject<String?, Never>`, per-path/wildcard revision counters, cache keyed by `(cacheRevision, documentRevision, blockHostRevision, storeID)`) and back both `editorDecorationsCache` and `anchoredBlocksCache` on `SpitiPluginHost` with it. Explicitly separate silent cache eviction (`clearEntry(for:)` / `clearEntries()`, zero subject emission) from reactive UI wakeups (`invalidate(for:allocateRevision:)`).
- **Rationale**: Eliminates verbatim duplication of `editorDecorations`'s cache/revision/subject machinery and shrinks `SpitiPluginHost.swift`. Crucially, ordinary local typing saves (`WorkspaceStore.didWrite` -> `recordNoteContentChanges(..., invalidateEditorPresentations: false)`) call `clearEntry(for:)` ONLY — never emitting on `anchoredBlocksCache.invalidatedSubject` — so routine typing saves never trigger main-actor provider refreshes or document re-projection while `updateProseSlice` maintains slice ranges in-place. Reactive wakeups fire only on explicit plugin `host.invalidate(logicalPath:)`, note-data mutations, config changes, or external sync (`invalidateEditorPresentations: true`).
- **Alternatives considered**:
  - Adding 4 parallel stored properties on `SpitiPluginHost`: rejected (duplicated mechanism + breaches `swift-file-line-ceiling` ratchet).
  - Emitting `anchoredBlocksCache.invalidatedSubject` on every `recordNoteContentChanges`: rejected (turns routine debounced typing saves into unnecessary main-actor refreshes and re-projection).

## Decision 4: CommonMark-Exact Boundaries & Whole-Prose Parse Context via `MarkdownProseParser.PreparedMarkdown`

- **Decision**: Extract `PreparedMarkdown` (the `swift-markdown` `Document` + original UTF-16 `SourceRange` mapper already owned by `MarkdownProseParser.swift`) into a shared internal helper `MarkdownProseBlockBoundaries.swift` (net-shrinking `MarkdownProseParser.swift`). `ProseParagraphSplitter.enclosingBoundaryUTF16(in:after:)` derives safe split boundaries exclusively from top-level `prepared.document.children` ranges, and `MarkdownProseStyler.style` accepts an optional `MarkdownProseSliceContext(fullProseText:sliceRange:)` when rendering split slices (`sliceCount > 1`), parsing `fullProseText` into `PreparedMarkdown`, walking only top-level nodes within `sliceRange`, and rebasing every `NSRange` by `-sliceRange.location`.
- **Rationale**: `SegmentedDocumentCodec.fencedCodeBlocks(in:)` misses blockquote-nested code fences (`> ```swift ... > ``` `), and styling isolated slice strings loses cross-paragraph CommonMark reference link definitions (`[label][ref]` when `[ref]: url` lives in another slice). Sharing `PreparedMarkdown` for both boundary splitting and slice-scoped rendering guarantees paragraphs, headings, lists, fenced code blocks, quoted fenced code blocks, and cross-slice reference links all parse and render identically to the unsplit prose block with zero duplicated Markdown parsers.
- **Alternatives considered**:
  - Styling each slice string in isolation: rejected because cross-slice reference link definitions break when a virtual block separates the link usage from its definition.
  - Calling `SegmentedDocumentCodec.fencedCodeBlocks(in:)`: rejected because it misses blockquote-nested code fences and duplicates Markdown block recognition outside the prose parser.

## Decision 5: `@ObservationIgnored` `EditorProjectionController` + O(1) Cached `EditorDisplayLayout`

- **Decision**: Encapsulate anchored-block sync, full-note-to-body UTF-16 translation, live in-place slice range adjustments, focused-prose slice freezing, and O(1)-cached `EditorDisplayLayout` inside a dedicated non-`@Observable` `EditorProjectionController` held via `@ObservationIgnored` on `SegmentedEditorSession`, paired with a single observed `projectionRevision: Int`.
- **Rationale**: Preserves `SegmentedEditorSession`'s zero-re-render typing hot path (where `_parsed` is `@ObservationIgnored` so `updateProse` never invalidates `SegmentedNoteEditor.body`), prevents O(N) paragraph splitting on every `displayLayout` read, keeps `SegmentedEditorSession.swift` under its 3,444-line guardrail ratchet, and prevents IME/caret disruption by deferring internal re-slicing of the currently focused prose block until `resegmentAfterProseBlur`.
- **Alternatives considered**:
  - Recomputing prose splits on an uncached `displayLayout` computed property: rejected (O(N) work per access and breaks typing-latency invariant).
  - Storing slice layouts in an `@Observable` dictionary on `SegmentedEditorSession`: rejected (mutating slice ranges on keystrokes would re-render `SegmentedNoteEditor.body` on every keystroke).

## Decision 6: Single `.proseSlice` Path & ID-Keyed Source Ranges

- **Decision**: Always project every `.prose` block as `.proseSlice(ProseSliceItem)` (`sliceIndex == 0` when unsplit) so `.block(index:block:)` never carries `.prose`, and pass `sourceRange: (UUID) -> NSRange?` into `EditorDisplayProjection.project` rather than a parallel `[NSRange]` array.
- **Rationale**: Eliminates dual rendering/navigation/decoration paths between unsplit and split prose, preserves SwiftUI `UITextView` identity (`EditorDisplayItemID.proseSlice(ProseSliceID(blockID: P, sliceIndex: 0))`) when a virtual block is inserted after paragraph 1, and avoids positional index mismatches when unpersisted empty prose blocks exist in `parsed.blocks`.
- **Alternatives considered**:
  - Keeping `.block(_, .prose)` for unsplit prose and `.proseSlice` only for split prose: rejected (dual path + tears down `UITextView` when first virtual block arrives).
