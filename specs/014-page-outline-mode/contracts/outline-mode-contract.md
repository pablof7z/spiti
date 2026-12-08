# UI, Editor & Persistence Contract: Page Outline Mode (Spec 014)

**Feature**: `014-page-outline-mode`  
**Date**: 2026-12-07  
**Target Platforms**: iOS 17.5+ (iPhone compact & iPad regular) and Mac Catalyst 14.5+

---

## 1. Entry Point & In-Place Swap Contract (`WorkspaceDocumentScreen`)

Located inside `WorkspaceDocumentScreen`'s top-right `[...]` (`Note Actions`, `accessibilityIdentifier: "note-actions"`) `Menu`:

- Shown whenever `activePath != nil && !isContact`.
- Menu item order:
  1. `Pin` / `Unpin`
  2. `Outline Mode` — `Label("Outline Mode", systemImage: "list.bullet.indent")`, `.accessibilityIdentifier("note-outline-mode")`
  3. `Properties`
  4. `Divider` + destructive `Delete` (when `hasSavedDocument`)
- Activating `Outline Mode` captures `outlineSession = PageOutlineEngine.hydrate(...)`, sets `outlineBuffer = outlineSession.initialBuffer`, and replaces the standard `BlockNoteEditor` **in-place** inside `WorkspaceDocumentScreen` with `BlockNoteEditor(..., mode: .outline)` — zero modal sheet or full-screen cover.

---

## 2. In-Place Toolbar & Error Chrome Contract (`WorkspaceDocumentScreen` in Outline Mode)

While `outlineSession != nil`:

- **Navigation Bar**:
  - Title: Owning page display title (`titleText`), inline display mode.
  - Subtitle: `"Outline Mode"` (replacing `firstPathSubtitle` and disabling the parent/sibling title menu while active).
  - Leading toolbar button: **Cancel** (`.accessibilityIdentifier("outline-cancel-button")`, replacing the Back button while active):
    - If `outlineBuffer == outlineSession.initialBuffer`: clears `outlineSession` immediately with zero writes.
    - If modified: presents `.confirmationDialog("Discard outline changes?", ...)` with destructive **Discard Changes** and cancel **Keep Editing**.
  - Trailing toolbar button: **Done** (`.fontWeight(.semibold)`, `.accessibilityIdentifier("outline-done-button")`, replacing `[...]`, `[+]`, and `peopleMenu` while active):
    - Runs `PageOutlineEngine.planCommit` and `store.applyOutlineCommit`.
    - On `.committed` or `.noChanges`: clears `outlineSession` (returning in-place to the normal `BlockNoteEditor`) and triggers `.success` sensory feedback when writes occurred.
- **Top Safe-Area Inset**:
  - **No live impact count banner or status strip**.
  - Only renders `outlineSaveFailureBanner` (`Couldn’t save outline`, `.accessibilityIdentifier("outline-save-failure-banner")`) with prominent **Retry** (`outline-retry-button`) if a commit fails.
- **Conflict Prompt**:
  - `.alert("Pages changed outside Outline Mode", ...)` listing affected page names with **Keep Editing** (cancel) and **Overwrite with Outline** (force commit).
- **Disappear Guard**:
  - If `WorkspaceDocumentScreen` disappears while `outlineSession != nil` and `outlineBuffer != outlineSession.initialBuffer` (e.g., user switches sidebar note on iPad/Mac), best-effort non-conflicting commit runs before clearing `outlineSession` so edits are not silently lost.

---

## 3. Editor Behavior Contract (`BlockNoteEditor` in `.outline` Mode)

`BlockNoteEditor` accepts `mode: BlockNoteEditorMode = .standard`:

| Capability | `.standard` Mode (Unchanged) | `.outline` Mode |
| --- | --- | --- |
| Borderless Markdown typography, bold/italic/code/#tags/@mentions | Enabled | Enabled |
| Visual indentation of continuation prose lines under bullets | Standard paragraph | Visually indented to align with parent bullet text; leading spaces suppressed cleanly |
| Bullet dot & hydrated link label styling | Blue when `linkTarget != nil` | Uniform neutral `.label` color for ALL bullets and hydrated workspace link labels (zero blue tinting; brackets/targets still hidden) |
| Trailing `[>]` sub-note caret button | Shown on focused list line | Hidden / disabled |
| Link tap navigation | Opens target note / URL | Disabled (tapping places caret for editing) |
| `DirectoryCardsFooterView` | Shown below document | Hidden |
| `MarkdownKeyboard` bar | Bold, Bullets, Checklist, Photo, Dismiss | Bold, Bullets, Checklist, **Outdent** (`keyboard-outdent`), **Indent** (`keyboard-indent`), Dismiss |
| Hardware keyboard shortcuts | `⌘B`, `⌘⇧8`, `⌘⇧7` | Plus `Tab` (Indent), `Shift+Tab` (Outdent), `⌘]` (Indent), `⌘[` (Outdent) |
| `indentEdit` scope | List items only | List items AND non-list continuation lines (including empty line at caret) |
| `returnEdit` on indented prose line | Returns to column 0 | Preserves leading indentation; on whitespace-only indented line, steps outdent by 2 spaces |
| Live collaborator markers | Shown | Hidden (buffered local editing session) |

---

## 4. Persistence Contract (`WorkspaceStore.applyOutlineCommit`)

```swift
func applyOutlineCommit(
    writes: [String: String],
    expectedSources: [String: String],
    forceOverwriteConflicts: Bool = false
) -> OutlineCommitResult
```

Guarantees:
1. If `writes.isEmpty`, returns `.noChanges` with zero disk/SQLite writes and zero `revisionTick` increments.
2. When `!forceOverwriteConflicts`, compares every `(path, expected)` in `expectedSources` against current `text(for: path)`. If any differ, returns `.conflict(OutlineConflict(changedPaths: ...))` with zero writes.
3. Runs `beforeSave?(content)` for each write (enabling deterministic save-failure testing).
4. On synced workspaces (`notes != nil`): commits all entries in `writes` in a single `notes.applyWorkspaceChanges(writes: peerWrites, deletes: [])` call, updates in-memory `markdown`, `modifiedAtByPath`, `pendingPaths`, `paths`, increments `revisionTick` once, and invokes `didSave?()`.
5. On Mac local folder mode (`folder != nil`): writes new files before updated existing files using `folder.write(content, to: path, replacing: markdown[path])`; if any file fails with `NotesFolderError.changedOnDisk`, returns `.conflict` (or `.failed` for other I/O errors) while keeping Outline Mode active.

---

## 5. Accessibility Identifiers & VoiceOver Contract

| Element | `accessibilityIdentifier` | VoiceOver Label / Hint |
| --- | --- | --- |
| Menu entry in `[...]` | `note-outline-mode` | `"Outline Mode"` / `"Edit and create nested pages in one outline"` |
| Cancel button | `outline-cancel-button` | `"Cancel"` |
| Done button | `outline-done-button` | `"Done"` / `"Saves outline and creates nested pages"` |
| Outdent keyboard button | `keyboard-outdent` | `"Outdent"` / `"Moves line left one level"` |
| Indent keyboard button | `keyboard-indent` | `"Indent"` / `"Moves line right one level"` |
| Error banner | `outline-save-failure-banner` | `"Couldn’t save outline"` + detail |
| Retry button | `outline-retry-button` | `"Retry"` |

All interactive targets MUST be ≥ 44×44pt and pass `XCUIApplication().performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL.
