# Contracts: Full Markdown Rendering and Parser-Backed Editing

**Feature**: `029-native-markdown-rendering` | **Date**: 2026-12-12

## 1. Parser Boundary Contract

- **Single Markdown parser**: All prose Markdown parsing in `apps/ios/Spiti` MUST use `swift-markdown` (`import Markdown`) behind a small internal wrapper (`MarkdownProseParser.swift`) rather than ad-hoc `NSRegularExpression` rules for Markdown syntax.
- **Single codec boundary**: `SegmentedNoteEditor`, `SegmentedEditorSession`, and `SegmentedProseTextView` MUST continue to route document-level block segmentation and source-range projection through `SegmentedDocumentCodec` (enforced by `check-ios-guardrails.py` rule `single-codec-boundary`).
- **Single hashtag parser**: All `#hashtag` detection inside parsed `Markdown.Text` nodes MUST call `WorkspaceHashtags.spans(in:)` (enforced by `check-ios-guardrails.py` rule `single-hashtag-parser`).

## 2. Read-Mode vs. Edit-Mode Rendering Contract

| Interaction Mode | Prose | Tables & Fenced Code | Checklists | Images & Widgets |
| --- | --- | --- | --- | --- |
| `.reading` | `MarkdownReadView` (full GFM AST) | Native SwiftUI table / code card with copy | Interactive native `SegmentedChecklistSection` | Native image / interactive widget |
| `.locked` | `MarkdownReadView` (full GFM AST) | Native SwiftUI table / code card with copy | Read-only `SegmentedChecklistSection` | Native image / read-only widget |
| `.editing` | `SegmentedProseTextView` (AST-backed prose) | Lossless raw monospace editor (`.table` / `.codeBlock`) | Editable `SegmentedChecklistSection` | Editable image / configurable widget |

## 3. Interactive Callbacks Preserved in Read Mode

`MarkdownReadView` MUST wire the exact same callbacks as `SegmentedProseTextView` so user interactions behave identically across modes:
- `onOpenLink: (String) -> Void` — tapping any wikilink pill or external Markdown link opens the target note or URL.
- `onOpenTag: (String) -> Void` — tapping any `#hashtag` opens the tag filter.
- `resolveLinkedEntry: (String) -> WorkspaceEntrySummary?` — resolves current note title, icon, and standalone bullet preview text dynamically against `store.revisionTick`.
- Copy button on fenced code blocks copies `code` (without fence delimiters) to `UIPasteboard.general.string` with subtle confirmation feedback.

## 4. Guardrail Contract

Before any commit in either Step 1 or Step 2:
- `xcodegen generate --spec apps/ios/project.yml` keeps `project.pbxproj` in sync.
- `python3 apps/ios/scripts/check-ios-guardrails.py` exits `0`.
- Step 2 removes `inlineTokenRegex` from `SegmentedProseTextView.swift` and adds a guardrail or unit-test invariant ensuring no regex Markdown parser is reintroduced.
