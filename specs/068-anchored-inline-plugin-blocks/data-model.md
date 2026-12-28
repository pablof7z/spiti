# Data Model: Anchored Virtual Inline Plugin Blocks

**Feature**: `068-anchored-inline-plugin-blocks`
**Date**: 2026-12-28

## 1. SDK Types (`SpitiPluginKit`)

### `PluginBlockFocusActions`
Shared focus/navigation callback bundle for both fenced and anchored inline plugin blocks.

| Field | Type | Notes |
| --- | --- | --- |
| `claimFocus` | `@MainActor () -> Void` | Marks plugin as active keyboard focus owner; resigns host fallback `EditorCommandResponderUIView`. |
| `releaseFocus` | `@MainActor () -> Void` | Releases plugin focus back to unfocused state. |
| `exitFocus` | `@MainActor (_ direction: PluginBlockVerticalDirection) -> Void` | Moves focus to adjacent display item above (`.up`) or below (`.down`). |
| `requestBlockSelection` | `@MainActor () -> Void` | Steps back from inner focus to host whole-block selection (`Escape` contract). |

### `PluginBlockActions` (Updated)
Fenced block callback bundle embedding `PluginBlockFocusActions`.

| Field | Type | Notes |
| --- | --- | --- |
| `updateSource` | `@MainActor (_ newSource: String, _ undoActionName: String?) -> Void` | Persists fenced block source change with document Undo support. |
| `focus` | `PluginBlockFocusActions` | Shared interactive focus callbacks. |

### `PluginAnchoredBlock`
Value descriptor returned by `PluginAnchoredBlockProviding.anchoredBlocks(for:context:)`.

| Field | Type | Constraints / Semantics |
| --- | --- | --- |
| `id` | `String` | Plugin-local stable identifier (non-empty). Host scopes into `PluginScopedID(pluginID:id:)`. |
| `utf16SourceRange` | `Range<Int>` | Full-note UTF-16 range (including frontmatter, matching `PluginEditorDecoration.utf16SourceRange`). |
| `sortOrder` | `Int` | Ascending tie-breaker when multiple anchored blocks resolve to the same boundary (default `0`). |
| `contentVersion` | `String` | Opaque fingerprint for `Equatable` `PluginBlockShell` diffing. |
| `acceptsFocus` | `Bool` | `true` offers `PluginBlockFocusRequest` on arrow entry when `allowsEditing == true`; `false` uses whole-block selection. |

### `PluginAnchoredBlockInput`
Equatable view input passed to `PluginAnchoredBlockProviding.makeAnchoredBlockView(input:actions:context:)`.

| Field | Type | Notes |
| --- | --- | --- |
| `blockID` | `String` | Matches `PluginAnchoredBlock.id`. |
| `noteLogicalPath` | `String` | Canonical logical path of the note. |
| `utf16SourceRange` | `Range<Int>` | Original full-note UTF-16 anchor range. |
| `contentVersion` | `String` | Matches `PluginAnchoredBlock.contentVersion`. |
| `isSelected` | `Bool` | `true` when `.virtualPluginBlock(scopedID)` is selected. |
| `isFocused` | `Bool` | `true` when `.pluginBlockFocus(.virtual(scopedID))` is active. |
| `allowsEditing` | `Bool` | Mirrors editor editability. |
| `focusRequest` | `PluginBlockFocusRequest?` | Present when host offers directional entry (`.start` / `.end`). |

## 2. Host & Projection Types (`apps/ios/Spiti`)

### `HostAnchoredBlock` (`Equatable`, `Hashable`, `Identifiable`)
| Field | Type | Notes |
| --- | --- | --- |
| `id` | `PluginScopedID` | Host-assigned `PluginScopedID(pluginID: plugin.pluginID, id: block.id)`. |
| `block` | `PluginAnchoredBlock` | Plugin-supplied descriptor. |

### `PluginAnchoredBlockHost`
Host-issued, plugin-bound capability delivered via `PluginAnchoredBlockProviding.onAnchoredBlockHostAttached(_:)`. Captures `plugin.pluginID` at the host boundary so plugins operate strictly on plugin-local `blockID: String` without constructing or spoofing `PluginScopedID`.

| Method | Signature | Notes |
| --- | --- | --- |
| `invalidate(logicalPath:)` | `@MainActor func invalidate(logicalPath: String)` | Invalidates `anchoredBlocksCache` for `logicalPath` only (does not invalidate `editorDecorationsCache`). |
| `focus(blockID:logicalPath:)` | `@MainActor func focus(blockID: String, logicalPath: String)` | Host scopes `(pluginID, blockID)` into `PluginScopedID` and dispatches `.focusAnchoredBlock` to the matching editor pane. |

### `ScopedPluginCache<Value>`
Generic non-`@Published` cache owned by `SpitiPluginHost` (instantiated for `[PluginEditorDecoration]` and `[HostAnchoredBlock]`).

| Member | Type | Notes |
| --- | --- | --- |
| `invalidatedSubject` | `PassthroughSubject<String?, Never>` | Emits canonical logical path or `nil` (wildcard) ONLY on `invalidate(for:allocateRevision:)`. |
| `entries` | `[CanonicalLogicalPath: Entry]` | Cached `Value` + `(cacheRevision, documentRevision, blockHostRevision, storeID)`. |
| `revisionsByPath` | `[CanonicalLogicalPath: Int]` | Per-path invalidation revision. |
| `wildcardRevision` | `Int` | Global invalidation floor. |
| `clearEntry(for:)` / `clearEntries()` | Silent eviction | Evicts stale cache entries without emitting on `invalidatedSubject` (used on ordinary local typing saves). |
| `invalidate(for:allocateRevision:)` | Reactive wakeup | Evicts cache, bumps revision, and emits on `invalidatedSubject` (used on explicit plugin invalidation, note-data mutation, config change, or external sync). |

### `ProseSliceID`, `ProseSliceSpan`, `ProseSliceLayout`, `ProseSliceItem`
| Type | Fields | Invariants |
| --- | --- | --- |
| `ProseSliceID` | `blockID: UUID`, `sliceIndex: Int` | `Hashable`, `Equatable`; `sliceIndex == 0` for unsplit prose. |
| `ProseSliceSpan` | `range: NSRange`, `separatorAfter: String` | UTF-16 span within the enclosing `.prose` block's `text`. |
| `ProseSliceLayout` | `slices: [ProseSliceSpan]` | Non-empty; `slices.map { text[span.range] + span.separatorAfter }.joined() == fullText`. |
| `ProseSliceItem` | `id: ProseSliceID`, `blockIndex: Int`, `sliceCount: Int`, `rangeInBlock: NSRange` | `Equatable`; live text read from `session.proseSliceText(for: id)` during typing; when `sliceCount > 1`, `session.proseSliceContext(for: id)` supplies `MarkdownProseSliceContext(fullProseText:sliceRange:)` so `MarkdownProseStyler` preserves cross-slice reference links. |

### `PluginBlockTarget` & `EditorSelection`
- `PluginBlockTarget`: `.fenced(UUID)` | `.virtual(PluginScopedID)` (`Equatable`, `Hashable`).
- `EditorSelection` updates:
  - `.prose(ProseSliceID)` (replaces `.prose(blockID: UUID)`)
  - `.pluginBlockFocus(PluginBlockTarget)` (replaces `.pluginBlockFocus(blockID: UUID)`)
  - `.virtualPluginBlock(PluginScopedID)` (new; non-deletable whole-block selection)
- `EditorDisplayItemID`: `.block(UUID)` | `.proseSlice(ProseSliceID)` | `.imageGallery(UUID)` | `.virtualPluginBlock(PluginScopedID)`.
- `EditorDisplayItem`:
  - `.proseSlice(ProseSliceItem)` (sole prose representation)
  - `.block(index: Int, block: SegmentedBlock)` (never `.prose`)
  - `.imageGallery(id: UUID, items: [ImageGalleryEntry])`
  - `.virtualPluginBlock(HostAnchoredBlock)`

## 3. State Transitions

1. **Typing in a split prose slice**: `updateProseSlice(for: sliceID, text: newSliceText)` splices `newSliceText` into `_parsed.blocks[index]` and calls `projectionController.applyInPlaceSliceEdit(blockID:sliceIndex:newLength:)` (both `@ObservationIgnored`). Zero `parsedStructureRevision` or `projectionRevision` bumps. If the edited slice's CommonMark link-reference-definition signature changed (`sliceCount > 1`), `projectionController.proseReferenceContextDidChange.send(blockID)` notifies only sibling `SegmentedProseTextView.Coordinator`s of that `blockID` to restyle in-place.
2. **Anchored block arrival / update / removal**:
   - Ordinary local typing saves (`WorkspaceStore.didWrite` -> `recordNoteContentChanges(..., invalidateEditorPresentations: false)`) call `anchoredBlocksCache.clearEntry(for:)` ONLY — zero `invalidatedSubject` emission, zero main-actor provider refresh, zero re-projection.
   - Explicit `host.invalidate(logicalPath:)`, note-data mutations, config changes, or external sync (`invalidateEditorPresentations: true`) call `anchoredBlocksCache.invalidate(for:allocateRevision:)` -> `SegmentedNoteEditor` receives the scoped signal -> calls `session.syncAnchoredBlocks(anchoredBlocks, bodySourceOffsetUTF16: bodySourceOffsetUTF16)` -> bumps `projectionRevision` ONLY if the anchored block list, `bodySourceOffsetUTF16`, or resolved slice boundaries actually changed (keeping the focused prose block's internal slice count frozen until `resegmentAfterProseBlur`).
3. **Cross-slice deletion**:
   - Backspace at offset 0 of `sliceIndex > 0` removes `slices[sliceIndex - 1].separatorAfter` in the underlying `.prose` block, persists with `"Delete"` Undo action, re-slices, and focuses `sliceIndex - 1` at the join offset.
   - Forward Delete at end of `sliceIndex < sliceCount - 1` removes `slices[sliceIndex].separatorAfter` symmetrically.
   - Backspace/Delete while `.virtualPluginBlock(scopedID)` is selected is a no-op.
4. **Undo/Redo**: `UndoSelection.prose(blockIndex:range:)` maps `range` through `projectionController.sliceSelection(for: blockID, fullRange: range)` to focus the matching `ProseSliceID` and local `NSRange`.
