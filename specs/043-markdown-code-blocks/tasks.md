# Tasks: Markdown Code Block Editor with Live Syntax Highlighting

**Input**: Design documents from `/specs/043-markdown-code-blocks/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/code-block-editor-contract.md`, `quickstart.md`

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (`US1`, `US2`, `US3`)
- Exact file paths included in every task description.

---

## Phase 1: Setup (Project & Baseline Verification)

**Purpose**: Verify baseline iOS guardrails and prepare workspace for new Swift modules.

- [x] T001 Verify baseline iOS guardrails pass via `python3 apps/ios/scripts/check-ios-guardrails.py` and confirm clean `git status` for tracked files

---

## Phase 2: Foundational (CommonMark Fence Codec & Projection Primitives)

**Purpose**: Fix root-cause fence parsing in `SegmentedDocumentCodec` and collapsed-fence mapping in `MarkdownEditingProjection` that all three user stories depend on.

- [x] T002 Implement `FencedCodeBlockDescriptor` scanner (citing `data-model.md` `FencedCodeBlockDescriptor.fullRange`, `FencedCodeBlockDescriptor.openingFenceRange`, `FencedCodeBlockDescriptor.openingLineEndRange`, `FencedCodeBlockDescriptor.bodyRange`, `FencedCodeBlockDescriptor.closingFenceRange`, `FencedCodeBlockDescriptor.closingCollapseRange`, `FencedCodeBlockDescriptor.fenceCharacter`, `FencedCodeBlockDescriptor.fenceLength`, `FencedCodeBlockDescriptor.leadingIndent`, `FencedCodeBlockDescriptor.containerPrefix`, `FencedCodeBlockDescriptor.language`, `FencedCodeBlockDescriptor.isClosed`) in `apps/ios/Spiti/SegmentedDocumentCodec.swift`, enforcing CommonMark `<= 3` leading spaces for top-level fences, EOF-inclusive unclosed-fence membership, and keeping unclosed fences inside a single `.prose` segment so `- [ ]` and `![alt](img)` inside unclosed fences are never split into `.checklist`/`.image` blocks
- [x] T003 [P] Extend `MarkdownEditingProjection` in `apps/ios/Spiti/MarkdownEditingProjection.swift` with collapsed code-fence support: end-of-body caret bias in `sourceOffset(forDisplayOffset:)` so carets at a collapsed closing fence map inside `FencedCodeBlockDescriptor.bodyRange`, cross-boundary selection cleanup in `edit(in:replacement:)` so crossed hidden fences are never stranded mid-line, and adjacent newline backspace guard so prose never fuses onto fence lines

**Checkpoint**: CommonMark fence parsing and collapsed-fence projection invariants are in place.

---

## Phase 3: User Story 1 - Unified Code Block Surface & Obsidian-Style Fence Visibility (Priority: P1) 🎯 MVP

**Goal**: Render fenced code blocks inline inside one continuous, evenly padded, rounded code surface (zero inter-line gaps, zero stubby closing-fence box, non-overlapping top-right language badge when collapsed), with Obsidian-style fence collapse/reveal on cursor entry/exit.

**Independent Test**: Open a note in edit mode with a multi-line `json` fenced code block; verify continuous rounded surface with uniform padding at offset 0, mid-document, and EOF (plus trailing-newline `extraLineFragmentRect`); move caret outside to verify fences collapse with non-overlapping language badge; move caret back in (including end-of-last-line tap) to verify fences reveal cleanly.

### Implementation for User Story 1

- [x] T004 [US1] Implement `NSObject`-backed `CodeBlockSurfaceInfo` (citing `data-model.md` `CodeBlockSurfaceInfo.blockID`, `CodeBlockSurfaceInfo.language`, `CodeBlockSurfaceInfo.showsBadge`, `CodeBlockSurfaceInfo.hasLeadingProse`, `CodeBlockSurfaceInfo.hasTrailingProse`) with value-based `isEqual(_:)`/`hash` and `.codeBlockSurface` attribute key in `apps/ios/Spiti/MarkdownProseParser.swift`, separating fenced `CodeBlock` styling from 4-space indented `CodeBlock` styling, passing active cursor/selection to collapse fences only when `isClosed && bodyRange.length > 0 && containerPrefix == nil`, dimming revealed fences in `UIColor.tertiaryLabel`, setting tight code paragraph styles with line-1 `tailIndent` badge clearance, and normalizing info strings to the first whitespace-delimited token
- [x] T005 [US1] Update `SegmentedPillLayoutManager` and `SegmentedProseTextView` in `apps/ios/Spiti/SegmentedProseTextView.swift` to draw one continuous rounded surface (`cornerRadius: 10`, adaptive surface fill, `0.5pt` separator hairline, vertical outset into canvas headroom, union with `extraLineFragmentRect` for trailing-newline cursor lines) and top-right monospace language badge when `showsBadge == true`, track `activeCodeBlockIndex` on `textViewDidChangeSelection` to re-style only on block boundary crossings, and include `.codeBlockSurface` changes in `patchTextStorage` `invalidateDisplay(forCharacterRange:)`
- [x] T006 [US1] Add projection collapse/reveal, cross-boundary edit, adjacent newline, and runtime UIKit hierarchy tests (`UIHostingController` asserting `UITextView` + `SegmentedPillLayoutManager`) in `apps/ios/SpitiTests/SegmentedEditorTests.swift`

**Checkpoint**: User Story 1 delivers unified rounded code surfaces and Obsidian-style fence collapsing with full lossless round-trip.

---

## Phase 4: User Story 2 - Auto-Closing Fences & Code-Editor Typing Ergonomics (Priority: P1)

**Goal**: Typing ```` ```[lang] ```` + Return auto-inserts the matching closing fence with cursor in between; inside code blocks, Return, closing delimiters, Tab/Shift-Tab, Backspace, and input traits behave like a proper code editor with complete prose isolation.

**Independent Test**: Type `hello world`, Return, ```` ```json ````, Return → closing ```` ``` ```` auto-inserted with cursor between; type `{`, Return, `"here": {`, Return, `}` → proper auto-indent and closing alignment; Tab/Shift-Tab indent/outdent single and multi-line selections; `#!/bin/bash`, `#include`, `#[derive]`, `@State`, and straight quotes remain uncorrupted.

### Implementation for User Story 2

- [x] T007 [P] [US2] Implement pure deterministic `CodeBlockEditEngine` (citing `data-model.md` §4 state transitions: `returnKey` auto-close with block-structure-aware lower-block guard, `returnKey` preserve/opener-increase/pair-split indentation, `closingDelimiter` outdent, `tab`/`shiftTab` single & multi-line indent/outdent, and `backspace` soft-indent step) in `apps/ios/Spiti/CodeBlockEditEngine.swift`
- [x] T008 [US2] Wire `CodeBlockEditEngine` and prose isolation into `apps/ios/Spiti/SegmentedProseTextView.swift`: route `shouldChangeTextIn`, `MarkdownInputTextView.deleteBackward()` (before `super`), and `finishNativeEdit()` (`insertText`/IME); add native `UIKeyCommand`s for `\t` and `Shift+\t` when inside a code block and autocomplete is hidden; dynamically toggle `UITextInputTraits` (`smartQuotesType`, `smartDashesType`, `autocorrectionType`, `autocapitalizationType`, `spellCheckingType`) on block entry/exit; guard `applyVisibleEdit` (skip `headingPrefix`/`needsHeadingSpace` and `typingBold`), `updateTypingAttributes()` (keep monospace for IME marked text), and `updateAutocomplete(for:)` (suppress `@mention`/`#tag`/`[[wikilink]]`) inside fenced code blocks
- [x] T009 [P] [US2] Add comprehensive unit tests for `CodeBlockEditEngine` (auto-close, lower-block guard, tilde & 4-backtick fences, Return indent/opener/pair-split, closing-brace outdent, Tab/Shift-Tab single & multi-line, soft-indent Backspace, tab-vs-space detection) in `apps/ios/SpitiTests/CodeBlockEditEngineTests.swift` and prose-isolation + runtime `UIKeyCommand`/`UITextInputTraits` hierarchy tests in `apps/ios/SpitiTests/SegmentedEditorTests.swift`

**Checkpoint**: User Story 2 delivers full code-editor typing ergonomics with zero prose interference.

---

## Phase 5: User Story 3 - Live Syntax Highlighting in Edit and Read Modes (Priority: P1)

**Goal**: Synchronous, live syntax highlighting across common languages in both edit mode and read mode (`MarkdownCodeBlockCard`), using adaptive Light/Dark semantic colors and cached per `(language, code)`.

**Independent Test**: Type `json`, `swift`, `yaml`, and `bash` fenced code blocks in edit mode; verify live token coloring on every keystroke with Emoji/CJK safety; switch to Read mode and verify `MarkdownCodeBlockCard` renders identical syntax colors alongside horizontal scroll and Copy.

### Implementation for User Story 3

- [x] T010 [P] [US3] Implement pure-Swift single-pass stateful `CodeSyntaxHighlighter` (citing `data-model.md` `CodeSyntaxToken`, `CodeTokenKind`, and `contracts/code-block-editor-contract.md` §3 language set & aliases) with declarative language tables, adaptive Apple semantic `UIColor` theme, and thread-safe LRU cache in `apps/ios/Spiti/CodeSyntaxHighlighter.swift`
- [x] T011 [US3] Integrate `CodeSyntaxHighlighter` into `apps/ios/Spiti/MarkdownProseParser.swift` (stripping/remapping `containerPrefix` for blockquoted/list-nested fences, preserving dimmed fence color) and normalize `parseReadBlocks` language info string to first token
- [x] T012 [US3] Integrate `CodeSyntaxHighlighter` into `MarkdownCodeBlockCard` in `apps/ios/Spiti/MarkdownReadView.swift` using `Text(AttributedString(highlighted))` while preserving existing language header, horizontal `ScrollView`, and Copy `Button`
- [x] T013 [P] [US3] Add unit tests for `CodeSyntaxHighlighter` (all supported languages & aliases, keywords inside strings/comments immunity, JSON/YAML key lookahead, Emoji/CJK UTF-16 range bounds, unknown-language fallback, cache hit) in `apps/ios/SpitiTests/CodeSyntaxHighlighterTests.swift` and read-mode `MarkdownReadView` runtime `UIScrollView` hierarchy test in `apps/ios/SpitiTests/SegmentedEditorTests.swift`

**Checkpoint**: All three user stories complete and independently verified.

---

## Phase 6: Polish, XcodeGen & Full Verification

**Purpose**: Regenerate Xcode project, run guardrails, full test suite, and Mac Catalyst build.

- [x] T014 Regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml` and run `python3 apps/ios/scripts/check-ios-guardrails.py`
- [x] T015 Run full `SpitiTests` suite on iOS Simulator and build for Mac Catalyst (`xcodebuild test` + `xcodebuild build`) to verify zero regressions and all new tests green
- [x] T016 Run `/interrogate` adversarial review on the implementation diff, fix any verified issues, and re-verify
- [x] T017 Run mandatory `after_implement` hooks (`speckit-native-ui-audit-review` and `speckit-ship-verify`)

---

## Dependencies & Execution Order

- **Phase 1 (T001)** → **Phase 2 (T002, T003 [P])**: Must complete first.
- **Phase 3 (US1: T004 → T005 → T006)**, **Phase 4 (US2: T007 [P], T008 → T009)**, and **Phase 5 (US3: T010 [P] → T011, T012 → T013)**:
  - `T007` (`CodeBlockEditEngine.swift`) and `T010` (`CodeSyntaxHighlighter.swift`) are completely independent new files and can be built in parallel with Phase 2/3!
  - `T004`/`T011` (`MarkdownProseParser.swift`) and `T005`/`T008` (`SegmentedProseTextView.swift`) integrate cleanly once `T002`, `T003`, `T007`, and `T010` are in place.
- **Phase 6 (T014 → T015 → T016 → T017)**: Final project generation, verification, adversarial challenge, and ship.
