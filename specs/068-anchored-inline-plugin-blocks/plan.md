# Implementation Plan: Anchored Virtual Inline Plugin Blocks

**Branch**: `068-anchored-inline-plugin-blocks` | **Date**: 2026-12-28 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/068-anchored-inline-plugin-blocks/spec.md`

## Summary

Add a non-destructive `PluginAnchoredBlockProviding` capability to `SpitiPluginKit` and extend `SpitiPluginHost`, `SegmentedEditorSession`, `SegmentedEditorNavigation`, and `SegmentedNoteEditor` so plugins can inject interactive SwiftUI blocks inline after any UTF-16 anchor's enclosing paragraph or block boundary without writing fenced markup into Markdown. Virtual blocks live purely in the view-projection layer (`EditorProjectionController` + `EditorDisplayProjection`), share one focus/shell contract (`PluginBlockFocusActions`, `PluginBlockShell`, `PluginBlockTarget`) with fenced plugin blocks, reuse `ScopedPluginCache<Value>` and `MarkdownProseParser`'s `swift-markdown` `PreparedMarkdown` top-level block AST, bind focus/invalidation to the owning plugin via `PluginAnchoredBlockHost`, and preserve the zero-re-render prose typing hot path.

## Technical Context

**Language/Version**: Swift 5.0 (Xcode / SwiftUI + UIKit; `SpitiPluginKit` SPM package)

**Primary Dependencies**: SwiftUI, UIKit (`UITextView`, `UIResponder`, `UIKeyInput`, `UIKeyCommand`, `UndoManager`), Combine (`PassthroughSubject`), Observation (`@Observable`), `SpitiPluginKit`, `NotesPeer`

**Storage**: None (virtual inline blocks are strictly non-destructive view projections; Markdown storage in Loro / `LocalNotes` is untouched)

**Testing**: XCTest (`SpitiTests`: unit tests for `ProseParagraphSplitter`, `EditorDisplayProjection`, `ScopedPluginCache`, `SegmentedEditorNavigation`, `SegmentedEditorSession`, `SpitiPluginHost`, plus mounted `UIHostingController` runtime hierarchy & interaction tests) via `tools/xcode-verify`; static guardrails via `python3 apps/ios/scripts/check-ios-guardrails.py`

**Target Platform**: iOS 26.0+ and Mac Catalyst (`apps/ios/project.yml`)

**Project Type**: Native Apple mobile/desktop application + local SwiftPM SDK (`apps/ios/SpitiPluginKit`)

**Performance Goals**: Zero `parsedStructureRevision` / `projectionRevision` bumps and zero `SegmentedNoteEditor.body` invalidation on prose keystrokes; O(1) cached `EditorDisplayLayout` reads; O(1) cached `anchoredBlocks(for:)` lookups on `@MainActor`

**Constraints**: Strict main-actor non-blocking plugin contract (no sync FFI or I/O in `anchoredBlocks(for:context:)`); zero new `@Published` properties on `WorkspaceStore` or `SpitiPluginHost`; `swift-file-line-ceiling` ratchets on `SpitiPlugin.swift`, `SpitiPluginHost.swift`, `SegmentedEditorSession.swift`, and `SegmentedNoteEditor.swift`; zero legacy shims or dual prose paths; Android parity out of scope for this wave (`android: not-verified`)

**Scale/Scope**: 7 new cohesive Swift files, 6 edited Swift files (`SpitiPluginKit` + `apps/ios/Spiti`), 1 new test file + migrations in `PluginHostTests.swift` and `SegmentedEditorTests.swift`, `xcodegen` project regeneration

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass. Plugins are compiled app-wide and host-scoped via `PluginScopedID(pluginID: plugin.pluginID, id: block.id)` so plugins cannot spoof another plugin's ID or mutate Markdown through anchored blocks.
- **II. Privacy by Default**: Pass. No new external network calls, telemetry, or diagnostic logging of note contents; anchored blocks are strictly in-memory UI projections.
- **III. Clear App Ownership**: Pass. Markdown remains the clean, household-readable source of truth — virtual blocks never inject markup into `.md` files. Ownership is cleanly separated: `SpitiPluginKit` owns pure SDK types, `SpitiPluginHost` owns per-path caching/invalidation via `ScopedPluginCache`, `EditorProjectionController` owns body-relative projection & caching, and `SegmentedNoteEditor` binds/renders.
- **IV. Reliable and Reversible Changes**: Pass. Virtual blocks never mutate Markdown; cross-slice Backspace/Forward Delete emits standard Undoable `"Delete"` steps; `UndoSelection.prose` maps whole-block ranges through current slice layouts so Undo/Redo stays reliable even if virtual blocks appear or disappear.
- **V. Verification on Real Workflows**: Pass. Verified with synthetic notes and test plugins in disposable in-memory `WorkspaceStore` / `SpitiPluginHost` fixtures, including mounted runtime hierarchy tests and `check-ios-guardrails.py`.

*Post-Phase-1 Re-check*: All 5 principles remain satisfied with zero violations.

## Native UI Platform Commitments (iOS 26 / Mac Catalyst)

This feature introduces no new chrome, toolbars, sheets, lists, or navigation containers. Every UI surface it touches uses real native SwiftUI / UIKit platform components already standard in `SegmentedNoteEditor`:

| Surface | Native Platform Component | Runtime Evidence |
| --- | --- | --- |
| Prose slices (`.proseSlice`) | `SegmentedProseTextView` (`UIViewRepresentable` wrapping real `UIKit.UITextView` with `NSLayoutManager` / `SegmentedPillLayoutManager`; receives `MarkdownProseSliceContext` when `sliceCount > 1` so `MarkdownProseStyler` preserves whole-prose parse context projected into slice-local ranges) inside `SwiftUI.ScrollView` + `SwiftUI.LazyVStack` | Mounted `UIHostingController` hierarchy test asserts two distinct `UITextView` instances exist when a 2-paragraph prose block is split by an anchored block, verifying per-slice text, cross-slice reference link rendering, and `isFirstResponder` focus routing. |
| Anchored virtual inline block container | `PluginBlockShell` (pure `SwiftUI.View`, `.equatable()`, `.onKeyPress`, standard SwiftUI overlay selection stroke) hosting plugin-provided `SwiftUI.AnyView` | Mounted hierarchy + runtime interaction test locates the plugin's native SwiftUI `Button` via accessibility identifier, invokes its action, verifies state update + `PluginBlockFocusActions` callbacks, and verifies zero Markdown mutation. |
| Keyboard command & whole-block selection responder | `EditorCommandResponderView` (`UIViewRepresentable` wrapping real `UIKit.UIView` conforming to `UIKit.UIKeyInput` with `UIKit.UIKeyCommand` and `SessionUndoManager: Foundation.UndoManager`) | Unit + runtime responder tests verify `EditorCommandResponderUIView` remains armed until `claimFocus()`, handles Up/Down/Escape/`Cmd+Z`, and treats Backspace/Delete on `.virtualPluginBlock` as a non-destructive no-op. |

## Runtime Signal & Invalidation Boundary

- **Cache freshness vs projection wakeups (Rule 9 separation)**:
  - **Ordinary local typing saves** (`WorkspaceStore.didWrite` -> `SpitiPluginHost.recordNoteContentChanges(..., invalidateEditorPresentations: false)`) call `editorDecorationsCache.clearEntry(for:)` and `anchoredBlocksCache.clearEntry(for:)` ONLY — **zero** `invalidatedSubject` emission, **zero** main-actor provider refresh, and **zero** document re-projection while `updateProseSlice` maintains live slice ranges in-place.
  - **Reactive projection wakeups** fire ONLY when `anchoredBlocksCache.invalidate(for:allocateRevision:)` is called (explicit plugin `anchoredBlockHost.invalidate(logicalPath:)`, `notifyScopedNoteDataMutation`, `emitWildcardNoteDataChange`, `bumpBlockHostRevision`, or external sync `recordNoteContentChanges(..., invalidateEditorPresentations: true)`).
- **Signal direction**: Plugin async fetch (off `@MainActor`) -> host-bound `PluginAnchoredBlockHost.invalidate(logicalPath:)` -> `SpitiPluginHost.anchoredBlocksCache.invalidate(for:)` -> `anchoredBlocksCache.invalidatedSubject.send(canonicalPath)` -> `SegmentedNoteEditor.onReceive` (filtered to matching path and changed cache revision) -> `session.syncAnchoredBlocks(...)` -> bumps `projectionRevision` ONLY if resolved anchored blocks, `bodySourceOffsetUTF16`, or slice boundaries actually changed (while keeping any currently focused prose block's internal slice count frozen until `resegmentAfterProseBlur`).
- **Cross-slice CommonMark reference-definition signal (scoped, zero editor-wide invalidation)**:
  - `EditorProjectionController` exposes a non-`@Published` `proseReferenceContextDidChange = PassthroughSubject<UUID, Never>()` keyed by `blockID`.
  - During `updateProseSlice` on a split prose block (`sliceCount > 1`), if the edited slice's link-reference-definition signature (`[label]: ...`) changed, `EditorProjectionController` emits `proseReferenceContextDidChange.send(blockID)`.
  - Sibling `SegmentedProseTextView.Coordinator` instances for that `blockID` subscribe directly to `proseReferenceContextDidChange` (ignoring self-edits) and restyle in-place using the updated `MarkdownProseSliceContext` — zero `SegmentedNoteEditor.body` re-render, zero `projectionRevision` bump, and zero plugin invalidation.
- **Blast radius**: Strictly scoped to the open `SegmentedNoteEditor` viewing `logicalPath` (and for reference-definition edits, strictly to sibling slices of the single edited `blockID`). Zero `WorkspaceStore` mutations, zero `SpitiPluginHost.objectWillChange` emissions, zero cross-invalidation of `editorDecorationsCache`, zero re-evaluation of sibling `PluginBlockShell` views (guarded by `Equatable` `PluginBlockShellInput`).
- **Main-actor safety**: `anchoredBlocks(for:context:)` is synchronous and strictly in-memory (matching `editorDecorations(for:context:)`). No blocking FFI, disk I/O, or uncancelled waits on `@MainActor`.

## Project Structure

### Documentation (this feature)

```text
specs/068-anchored-inline-plugin-blocks/
├── spec.md                                      # Feature specification
├── plan.md                                      # This file
├── research.md                                  # Phase 0 design decisions
├── data-model.md                                # Phase 1 entities & state transitions
├── quickstart.md                                # Phase 1 validation guide
└── contracts/
    └── spiti-plugin-kit-anchored-blocks.swift   # Public SpitiPluginKit contract
```

### Source Code (repository root)

```text
apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/
├── PluginAnchoredBlocks.swift                   # NEW: PluginBlockFocusActions, PluginAnchoredBlock, PluginAnchoredBlockInput, PluginAnchoredBlockHost (plugin-bound invalidate & focus), PluginAnchoredBlockProviding
└── SpitiPlugin.swift                            # EDITED (net-shrunk): PluginBlockActions embeds focus (PluginEditorHost unchanged; PluginScopedID never exposed to anchored-block plugins)

apps/ios/Spiti/Plugins/
├── ScopedPluginCache.swift                      # NEW: Generic non-@Published ScopedPluginCache<Value> separating silent clearEntry(for:)/clearEntries() from reactive invalidate(for:allocateRevision:)
├── SpitiPluginHost.swift                        # EDITED (net-shrunk): Replaces raw decoration cache fields with editorDecorationsCache & anchoredBlocksCache; wires silent clearEntry on local typing saves and reactive invalidate on external/note-data/config changes; delivers plugin-bound PluginAnchoredBlockHost on attach
└── SpitiPluginHost+AnchoredBlocks.swift         # NEW: HostAnchoredBlock (Equatable), makeAnchoredBlockHost(for:), anchoredBlocks(for:), makeAnchoredBlockView(...), invalidateAnchoredBlocks(for:)

apps/ios/Spiti/
├── MarkdownProseBlockBoundaries.swift           # NEW (extracted from MarkdownProseParser.swift): internal PreparedMarkdown, MarkdownProseSliceContext(fullProseText:sliceRange:), and topLevelBlockRanges(in:) using swift-markdown AST so MarkdownProseParser and ProseParagraphSplitter share one CommonMark AST
├── MarkdownProseParser.swift                    # EDITED (net-shrunk): Uses internal PreparedMarkdown from MarkdownProseBlockBoundaries.swift; MarkdownProseStyler.style accepts optional MarkdownProseSliceContext, walks nodes within sliceRange, and rebases NSRanges into slice-local coordinates (preserving cross-slice reference link definitions)
├── SegmentedProseTextView.swift                 # EDITED (net-neutral/shrunk via helper extraction to MarkdownProseBlockBoundaries.swift): Threads optional sliceContextProvider into MarkdownProseStyler.style and subscribes Coordinator to scoped proseReferenceContextDidChange (for split slices only) so sibling slices restyle when a reference link definition changes
├── SegmentedProseSlicing.swift                  # NEW: ProseSliceID, ProseSliceSpan, ProseSliceLayout, ProseParagraphSplitter (deriving safe split boundaries exclusively from MarkdownProseBlockBoundaries.topLevelBlockRanges so paragraphs, headings, lists, fences, and blockquote-nested fences are never split), body-relative EditorDisplayProjection
├── EditorProjectionController.swift             # NEW: @ObservationIgnored controller for anchored-block sync, frontmatter offset translation, focused-prose freeze, in-place typing shifts, O(1) displayLayout cache, and scoped proseReferenceContextDidChange (PassthroughSubject<UUID, Never>) emitted only when a split prose block's reference-definition signature changes
├── PluginBlockShell.swift                       # NEW (extracted from SegmentedNoteEditor.swift): PluginBlockCallbackBox, PluginBlockBoxRegistry (keyed by PluginBlockTarget), PluginBlockShellInput, unified Equatable PluginBlockShell
├── SegmentedEditorNavigation.swift              # EDITED: PluginBlockTarget, EditorSelection (.prose(ProseSliceID), .pluginBlockFocus(PluginBlockTarget), .virtualPluginBlock), EditorDisplayItemID, single .proseSlice path, display-layout navigation
├── SegmentedEditorSession.swift                 # EDITED (net-shrunk): Owns @ObservationIgnored projectionController + projectionRevision; delegates displayLayout
├── SegmentedEditorSession+AnchoredBlocks.swift  # NEW: syncAnchoredBlocks, proseSliceText, updateProseSlice, cross-slice Backspace/ForwardDelete, unified plugin block focus & source update methods, UndoSelection slice mapping
└── SegmentedNoteEditor.swift                    # EDITED (net-shrunk): Observes anchoredBlocksCache.invalidatedSubject, renders .proseSlice & .virtualPluginBlock via PluginBlockShell, keys geometry/focus tokens by ProseSliceID, handles .focusAnchoredBlock

apps/ios/SpitiTests/
├── AnchoredPluginBlocksTests.swift              # NEW: Unit + mounted UIHostingController hierarchy/interaction tests
├── PluginHostTests.swift                        # EDITED: Migrate PluginBlockActions.focus, editorDecorationsCache.invalidatedSubject
└── SegmentedEditorTests.swift                   # EDITED: Migrate EditorSelection.prose(ProseSliceID) / .pluginBlockFocus(PluginBlockTarget) call sites
```

**Structure Decision**: Extract cohesive single-owner Swift files under `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/`, `apps/ios/Spiti/Plugins/`, and `apps/ios/Spiti/` so every existing monolith (`SpitiPlugin.swift`, `SpitiPluginHost.swift`, `MarkdownProseParser.swift`, `SegmentedEditorSession.swift`, `SegmentedNoteEditor.swift`) shrinks or stays strictly below its `check-ios-guardrails.py` line-ceiling ratchet. Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`.

## Complexity Tracking

No Constitution Check violations. No complexity exceptions required.
