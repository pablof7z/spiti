# Implementation Plan: Markdown Code Block Editor with Live Syntax Highlighting

**Branch**: `043-markdown-code-blocks` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/043-markdown-code-blocks/spec.md`

## Summary

Upgrade fenced Markdown code blocks in Spiti+ so they render as a single unified, evenly padded, rounded code container inline inside `SegmentedProseTextView` (zero nested scroll views, zero per-line gray bar gaps), with Obsidian-style fence collapsing and a non-overlapping language badge when the cursor leaves, live synchronous syntax highlighting shared with read mode (`MarkdownCodeBlockCard`), and a deterministic `CodeBlockEditEngine` providing auto-closing fences on Return, smart indentation, closing-delimiter outdent, Tab/Shift-Tab indent/outdent, soft-indent Backspace, and prose substitution suppression.

## Technical Context

**Language/Version**: Swift 5 (Xcode / iOS 26.0+ & Mac Catalyst 14.5+)
**Primary Dependencies**: UIKit (`UITextView`, `NSLayoutManager`, `UIKeyCommand`, `UITextInputTraits`), SwiftUI (`MarkdownReadView`), `swift-markdown` (already in `apps/ios/project.yml`); zero new external dependencies.
**Storage**: Plain-text Markdown files on disk via existing `WorkspaceStore` / `NotesPeer` (unchanged; 100% lossless).
**Testing**: XCTest (`SpitiTests`, `SpitiUIReviewTests`) + `apps/ios/scripts/check-ios-guardrails.py`.
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst.
**Project Type**: Native iOS / Mac Catalyst application (`apps/ios/Spiti`).
**Performance Goals**: Sub-millisecond lexical tokenization per code block (<2 ms for typical 100-line blocks; <16 ms total frame budget), cached per `(language, code)` so prose edits elsewhere in the note do not re-tokenize unchanged code blocks; `NSObject`-backed `CodeBlockSurfaceInfo` so `patchTextStorage` skips unchanged code blocks on every keystroke.
**Constraints**: Single-codec boundary (`SegmentedDocumentCodec` / `MarkdownProseParser`), no `#available(iOS ...)` fallbacks, no `.ultraThinMaterial`/`.thinMaterial` custom chrome, native UIKit/SwiftUI controls only, lossless plain-text Markdown round-trip.
**Scale/Scope**: 2 new pure Swift modules (`CodeSyntaxHighlighter.swift`, `CodeBlockEditEngine.swift`), targeted updates to `SegmentedDocumentCodec.swift`, `MarkdownEditingProjection.swift`, `MarkdownProseParser.swift`, `SegmentedProseTextView.swift`, and `MarkdownReadView.swift`, plus unit & runtime hierarchy tests.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass. No new automation, agent triggers, or permission surfaces. Locked notes remain strictly read-only while displaying syntax-highlighted code blocks.
- **II. Privacy by Default**: Pass. 100% on-device lexical highlighting and local editing; zero network calls, zero telemetry, zero external disclosure.
- **III. Clear App Ownership**: Pass. Plain-text Markdown remains the sole source of truth on disk; zero proprietary metadata or hidden markers written to notes. Simplest native design with zero external dependency sprawl.
- **IV. Reliable and Reversible Changes**: Pass. Every auto-close fence, smart indent, and Tab/Shift-Tab edit executes as a single atomic `MarkdownEdit` on the existing `sourceUndoManager`, preserving clean Undo/Redo and CRDT sync safety.
- **V. Verification on Real Workflows**: Pass. Covered by unit tests (`CodeSyntaxHighlighterTests`, `CodeBlockEditEngineTests`, `SegmentedEditorTests`), `check-ios-guardrails.py`, Mac Catalyst build, and live iOS Simulator visual verification in Light, Dark, and Accessibility Dynamic Type using synthetic notes.

*Post-Design Re-check*: All five principles remain satisfied with zero violations.

## Native UI Commitment

Every UI surface uses real native UIKit and SwiftUI primitives:
- **Edit-mode editor**: Existing native `UITextView` (`MarkdownInputTextView`) backed by `NSTextStorage` and `SegmentedPillLayoutManager: NSLayoutManager` drawing the code surface and non-overlapping top-right language badge directly in `drawBackground(forGlyphRange:at:)` using semantic `UIColor`s (no custom `.ultraThinMaterial`/`.thinMaterial` chrome, no fake SwiftUI text-editor wrappers, no nested scroll views).
- **Keyboard shortcuts**: Native `UIKeyCommand` (`\t` and `Shift+\t`) on `MarkdownInputTextView`.
- **Text input behavior**: Native `UITextInputTraits` (`smartQuotesType`, `smartDashesType`, `autocorrectionType`, `autocapitalizationType`, `spellCheckingType`) toggled cleanly on `UITextView`, plus `deleteBackward()` override and `finishNativeEdit()` routing so `insertText` and `deleteBackward` never bypass `CodeBlockEditEngine`.
- **Read-mode code card**: Existing native SwiftUI `MarkdownCodeBlockCard` in `MarkdownReadView.swift` rendering `Text(AttributedString(highlighted))` with native `ScrollView(.horizontal)`, native `Button` Copy action, and semantic `Color(uiColor:)`.
- **Runtime UIKit hierarchy tests (`SpitiTests`)**:
  - Mount `SegmentedProseTextView` in a `UIHostingController`, force layout, and assert that a real `UITextView` (`MarkdownInputTextView`) backed by `SegmentedPillLayoutManager` exists in the live view hierarchy, exposes native `UIKeyCommand`s for Tab/Shift-Tab when the caret is inside a fenced code block, and toggles native `UITextInputTraits` (`smartQuotesType == .no`, `autocorrectionType == .no`, `autocapitalizationType == .none`) inside vs. outside code blocks.
  - Mount `MarkdownReadView` containing a fenced `json` code block in a `UIHostingController`, force layout, and assert a real `UIScrollView` exists in the live view hierarchy for the horizontal code scroll container alongside the native Copy button.

## Project Structure

### Documentation (this feature)

```text
specs/043-markdown-code-blocks/
├── plan.md              # This file
├── research.md          # Phase 0 architecture & engine research
├── data-model.md        # Phase 1 in-memory models & edit state transitions
├── quickstart.md        # Phase 1 verification & visual review guide
├── contracts/
│   └── code-block-editor-contract.md
└── tasks.md             # Phase 2 output ($speckit-tasks)
```

### Source Code (repository root)

```text
apps/ios/
├── Spiti/
│   ├── CodeSyntaxHighlighter.swift     # NEW: Single-pass stateful lexer, language definitions, adaptive semantic palette, LRU cache
│   ├── CodeBlockEditEngine.swift       # NEW: Pure deterministic fenced-code edit state machine (auto-close, smart Return, outdent, Tab/Shift-Tab, Backspace)
│   ├── SegmentedDocumentCodec.swift    # UPDATE: CommonMark <=3-space fence rule, keep unclosed fences from splitting checklists/images, FencedCodeBlockDescriptor scanner
│   ├── MarkdownEditingProjection.swift # UPDATE: Collapsed code-fence caret bias (land inside bodyRange), cross-boundary selection fence cleanup, adjacent newline guard
│   ├── MarkdownProseParser.swift       # UPDATE: Distinguish fenced vs. indented CodeBlock, container-prefix-aware nested fences, first-token language normalization (edit + read), syntax token styling, NSObject CodeBlockSurfaceInfo
│   ├── SegmentedProseTextView.swift    # UPDATE: Unified rounded code surface + badge clearance + extraLineFragmentRect in SegmentedPillLayoutManager, CodeBlockEditEngine hookup (shouldChangeTextIn + deleteBackward + finishNativeEdit), guard heading/bold/autocomplete/IME typingAttributes inside code, Tab/Shift-Tab keyCommands, dynamic UITextInputTraits, .codeBlockSurface display invalidation
│   └── MarkdownReadView.swift          # UPDATE: Share CodeSyntaxHighlighter in MarkdownCodeBlockCard
├── SpitiTests/
│   ├── CodeSyntaxHighlighterTests.swift # NEW: Language token tests, UTF-16/Emoji safety, cache, fallback
│   ├── CodeBlockEditEngineTests.swift   # NEW: Auto-close (including lower-block guard), indent/outdent, Tab/Shift-Tab, Backspace, edge cases
│   └── SegmentedEditorTests.swift       # UPDATE: Fence collapse/reveal projection, cross-boundary edits, shebang/#include/bold/autocomplete/IME guards, runtime UIKit hierarchy tests, lossless round-trip
└── Spiti.xcodeproj/project.pbxproj      # Regenerated via xcodegen generate --spec apps/ios/project.yml
```

**Structure Decision**: Extends the existing `apps/ios/Spiti/` modular layout with two pure, self-contained Swift files (`CodeSyntaxHighlighter.swift` and `CodeBlockEditEngine.swift`) while fixing the underlying codec (`SegmentedDocumentCodec`), projection (`MarkdownEditingProjection`), parser (`MarkdownProseParser`), and `UITextView` integration (`SegmentedProseTextView`) at their root causes.

## Complexity Tracking

No Constitution violations. No complexity waivers needed.
