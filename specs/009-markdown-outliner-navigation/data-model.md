# Data Model: Markdown Outliner & Workflowy-Style Child Expansion

**Feature**: `specs/009-markdown-outliner-navigation`  
**Date**: 2026-12-06

## Entities

### 1. `OutlineNode` (ephemeral UI projection unit)

Represents one rendered line/block in the active outliner screen, mapped back to its exact owning Markdown file.

| Field | Type | Constraints / Rules |
|-------|------|---------------------|
| `id` | `String` | Non-empty, unique within the projected outline (`"<branchKey>|<ownerPath>#<blockIndex>"`), stable across edits within the same structure. |
| `ownerPath` | `String` | Validated normalized workspace-relative `.md` path (`WorkspacePath.normalize`). |
| `blockIndex` | `Int` | `>= 0` index in `MarkdownBlocks.parse(body)` of `ownerPath`, or `0` for a virtual empty child placeholder (`isVirtualEmptyChild == true`). |
| `block` | `MarkdownBlock` | Exact parsed Markdown block in `ownerPath`. |
| `visualDepth` | `Int` | `>= 0`; equals `branchBaseDepth + block.indentLevel`. |
| `resolvedLinkPath` | `String?` | Normalized workspace `.md` path if `block.linkTarget` resolves inside the workspace; `nil` for external URLs or unlinked items. |
| `isExpanded` | `Bool` | True iff `resolvedLinkPath != nil`, `!isCycle`, and `ExpansionStateStore.isExpanded(childPath:in:)` is true. |
| `isCycle` | `Bool` | True iff `resolvedLinkPath` (case-insensitive) is already present in the active ancestor chain. |
| `isVirtualEmptyChild` | `Bool` | True only for an inline editable placeholder rendered inside an expanded empty/uncreated child file. |
| `isPlaceholderTitle` | `Bool` | True only when the root note is empty and this is block `0`. |

### 2. `ExpansionStateStore` (per-device persisted state)

Stores which linked child paths are expanded inside each parent note on the current device.

| Field | Type | Constraints / Rules |
|-------|------|---------------------|
| `storageKey` | `String` | Fixed `UserDefaults` key (`"household-notes-expanded-branches-v1"`), scoped to `HouseholdNotesApp.preferences` (isolated per review run in UI Review). |
| `entries` | `[String: [String]]` | Map of lowercased normalized `parentPath` → deduplicated array of lowercased normalized expanded `childPath`s. Empty arrays are pruned. |

**State transitions**:
- `toggleExpanded(childPath, in: parentPath)` → inserts or removes normalized `childPath` under normalized `parentPath` and persists immediately to `UserDefaults`.
- `setExpanded(true/false, childPath, in: parentPath)` → idempotently sets state and persists.
- Never writes into `.md` files or syncs across peers.

### 3. `MarkdownBlock` Subtree & Reconciliation Operations (pure transforms on UTF-8 Markdown body)

- **Subtree range** (`MarkdownBlocks.subtreeRange(at:in:)`):
  - Defined for any `block` with `block.isListItem == true` at index `i` with `indentLevel == L`.
  - Covers `i..<end` where `end` is the first index `> i` whose block is not a list item or has `indentLevel <= L`.
- **Subtree move** (`MarkdownBlocks.moveSubtree(from:to:in:)`):
  - Rejects moves where `source` is not a list item, `destination` falls inside `source`'s own subtree range, or `source == destination`.
  - Preserves exact raw line bytes, relative indentation, checkboxes, and Markdown links for every line in the moved subtree.
- **Directory link reconciliation** (`MarkdownBlocks.reconcileLinks(in:sourcePath:missingTargets:)`):
  - Deduplicates list-item lines whose resolved workspace link target already appeared earlier in the document (case-insensitive).
  - Appends `- [<escapedTitle>](<relativeLink>)` for each target in `missingTargets` not already linked anywhere in the document, inserting after the last top-level bullet item (if a bullet list exists) or appending a new bullet list at the bottom.
