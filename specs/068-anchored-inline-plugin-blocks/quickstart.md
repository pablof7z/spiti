# Quickstart & Validation Guide: Anchored Virtual Inline Plugin Blocks

**Feature**: `068-anchored-inline-plugin-blocks`
**Date**: 2026-12-28

## Prerequisites

- Repo root: `/Users/pablofernandez/Work/household`
- Xcode project regenerated after adding new Swift files:
  ```sh
  xcodegen generate --spec apps/ios/project.yml
  ```

## 1. Static Guardrails & Structural Checks

Verify zero guardrail violations (file-line-ceiling ratchets, native UI rules, zero new `@Published` properties on `WorkspaceStore`/`SpitiPluginHost`, `pbxproj` sync, effect-dependency graph):

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

**Expected outcome**: Exits `0` with all checks passing.

## 2. Targeted Unit & Runtime Hierarchy Verification (`SpitiTests`)

Run the targeted XCTest suites via `tools/xcode-verify` covering:
- `ProseParagraphSplitter` & `EditorDisplayProjection` (multi-paragraph splits, fenced code blocks with blank lines, trailing newlines, empty point anchors, frontmatter offset translation, non-prose anchors, tie sorting, unpersisted empty prose blocks, bit-exact Markdown round-trip).
- `ScopedPluginCache` & `SpitiPluginHost` (host-assigned `PluginScopedID` scoping, independent decoration vs anchored-block invalidation, full lifecycle invalidation across store attach/peer switch/note-data/content changes, `focusAnchoredBlock` dispatch).
- `SegmentedEditorSession` & `SegmentedEditorNavigation` (Up/Down directional focus into/out of virtual blocks, `claimFocus`/`releaseFocus`/`exitFocus`/`requestBlockSelection`, Escape, `Cmd+Z`/`Cmd+Shift+Z`, cross-slice Backspace/Forward Delete, non-destructive Backspace/Delete on selected `.virtualPluginBlock`, zero `parsedStructureRevision`/`projectionRevision` bumps on `updateProseSlice`, focused-prose freeze until blur, Undo/Redo across virtual block appearance/removal).
- Mounted runtime hierarchy & interaction test (`SegmentedNoteEditor` hosted in `UIHostingController` on Mac Catalyst / iOS Simulator): verifies real `UITextView` instances for each `.proseSlice`, real `PluginBlockShell` rendering for the anchored virtual block between slices, accessibility lookup + interactive control action inside the virtual block, and byte-identical Markdown before/during/after lifecycle transitions.

```sh
WORKLOAD_QUEUE_TITLE="Verify anchored virtual inline plugin blocks" \
WORKLOAD_QUEUE_REASON="Run SpitiTests for anchored inline plugin blocks" \
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/AnchoredPluginBlocksTests \
  -only-testing:SpitiTests/PluginHostTests \
  -only-testing:SpitiTests/SegmentedEditorTests
```

**Expected outcome**: All selected test classes execute at least one test and pass with zero failures.

## 3. Reference Contracts & Data Model

- SDK protocol & types: [contracts/spiti-plugin-kit-anchored-blocks.swift](contracts/spiti-plugin-kit-anchored-blocks.swift)
- Data model & state transitions: [data-model.md](data-model.md)
- Design decisions & trade-offs: [research.md](research.md)
