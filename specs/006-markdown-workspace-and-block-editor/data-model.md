# Data Model: Markdown Filesystem Workspace, Loro Sync & Block Editor

**Feature**: `specs/006-markdown-workspace-and-block-editor`  
**Date**: 2026-12-06

## 1. Workspace Path (`WorkspacePath`)

Normalized relative POSIX path inside the workspace root (never leading `/`, never `..`, never `.` segments, never hidden dot-files/folders like `.loro` or `.git`).

- **Examples**:
  - Root home document: `"README.md"`
  - Top-level sibling note: `"project1.md"`
  - Child note of `project1.md`: `"project1/budget.md"`
  - Explicit folder README: `"trips/README.md"`
- **Validation rules**:
  - Must end with `.md` (case-insensitive check normalized cleanly).
  - Path segments MUST NOT be empty, `.`, `..`, start with `.`, or contain `\0`, `\`, `:`, or control characters.
  - Resolved filesystem path MUST remain strictly inside `realpath(notesDir)`.
- **Directory mapping (Option A)**:
  - For `<dir>/README.md` (or root `README.md`): companion directory for unlinked siblings is `<dir>` (or root `""`).
  - For leaf `<dir>/<stem>.md` (where `<stem> != README`): companion directory for child notes and unlinked children is `<dir>/<stem>` (e.g., `project1.md` → `project1/`).
  - Slug generation: lowercase ASCII/Unicode letters & digits joined by `-`, trimmed, fallback `"note"`; collision avoidance appends `-2`, `-3`, … against existing workspace paths.

## 2. Loro Document Record (`WorkspaceDocState`)

- **Backend**:
  - Human-readable file: `<notesDir>/<path>` (UTF-8 Markdown with optional YAML frontmatter).
  - Sidecar snapshot: `<stateDir>/loro/<sha256(path)>.loro` (Loro binary snapshot) + `<stateDir>/loro/index.json` mapping `path -> { snapshotFile, lastDiskSha256, updatedAtMS }`.
  - Loro container schema: `doc.getText("content")` holds the complete UTF-8 Markdown file text (including YAML frontmatter if present).
- **iOS Local Store (`WorkspaceStore`)**:
  - Local mirror inside App Support (or temporary dir in UI Review):
    - Real local `.md` cache + per-path `.loro` binary snapshot + local `LoroDoc` instances in memory.
    - Tracks `pendingPaths: Set<String>` (paths with local Loro updates not yet acknowledged by server), `roster: HouseholdRoster?`, `displayName: String`, and `lastModifiedByPath: [String: Date]`.
    - Works 100% offline: edits mutate local `LoroDoc` (`LoroText.update` / splice), persist `.loro` snapshot + `.md` mirror atomically, and sync deltas via `LoroDoc.export(mode: .updates(from: serverVersionVector))` on reconnect.

## 3. Document Blocks (`MarkdownBlock`)

Lossless structural parse of a note's body (excluding YAML frontmatter, which `NoteDocument` preserves intact):

| Kind | Fields | Markdown Form |
|------|--------|---------------|
| `.heading` | `id`, `level: Int (1..3)`, `lineRange: NSRange`, `markerRange: NSRange`, `text: String`, `isImplicitTitle: Bool` | `# Title` or first non-empty plain line |
| `.paragraph` | `id`, `range: NSRange`, `text: String` | One or more non-list text lines (or blank spacer line) |
| `.bullet` | `id`, `indentLevel: Int`, `lineRange: NSRange`, `prefixRange: NSRange`, `contentRange: NSRange`, `label: String`, `linkTarget: String?`, `isExternalLink: Bool` | `* project1` or `* [project1](project1.md)` |
| `.checklist` | `id`, `checked: Bool`, `indentLevel: Int`, `lineRange: NSRange`, `prefixRange: NSRange`, `stateRange: NSRange`, `contentRange: NSRange`, `label: String`, `linkTarget: String?`, `isExternalLink: Bool` | `- [ ] Shampoo` or `- [x] [Flight ticket](flight-ticket.md)` |
| `.codeBlock` | `id`, `range: NSRange`, `raw: String` | Fenced ```` ``` ... ``` ```` block |

- **Exact UTF-16 Range Invariant**: Concatenating all parsed block raw slices reproduces the note body **byte-for-byte**. Every block edit splices directly into the note's `LoroText` at exact character offsets, keeping live collaboration and external file writes lossless.

## 4. Unlinked Appendix Entry (`DirectoryEntry`)

Computed dynamically for any opened `WorkspacePath`:
- Lists all `.md` files directly inside the document's companion directory (and direct subdirectories containing at least one `.md` file, resolving to `<subdir>/README.md`) **excluding**:
  - The current document itself (`README.md`), and
  - Any path already referenced by a relative Markdown link inside the current document (supporting both `[Label](target.md)` and bare `[target.md]`).
- Sorted alphabetically by display title (with directories or recent files clearly labeled).

## 5. Pending Sub-Note Draft (`PendingSubNote`)

Ephemeral navigation target pushed when swiping left on an unlinked bullet/checklist item:
- `parentPath: String` (e.g., `"README.md"` or `"project1.md"`)
- `itemLineOffset: Int` / `itemAnchorLabel: String`
- `targetPath: String` (e.g., `"project1.md"` or `"project1/budget.md"`)
- `initialTitle: String` (pre-filled or placeholder from the list item's label)
- `promoted: Bool` — transitions `false → true` on the **first non-empty user edit**:
  1. Creates `targetPath` in `WorkspaceStore` (saving to disk / Loro).
  2. Updates the parent item in `parentPath` from `* project1` to `* [project1](project1.md)` (or `- [ ] Flight ticket` → `- [ ] [Flight ticket](flight-ticket.md)`).
  3. If the user navigates back while `promoted == false`, nothing is written to disk or parent.
