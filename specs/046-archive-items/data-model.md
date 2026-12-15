# Data Model: Archive Items (Recursive Soft-Hide)

**Feature**: `046-archive-items`  
**Date**: 2026-12-15

## 1. Frontmatter Property (`NoteDocument`)

- **Key**: `archived` (case-insensitive lookup via `NoteDocument.normalizedKey`)
- **Type**: YAML scalar boolean (`true` / `false`)
- **Semantics**:
  - `isArchived: Bool` returns `true` iff the `archived` frontmatter row value (trimmed, lowercased) equals `"true"`.
  - `settingArchived(_ archived: Bool) throws -> String`:
    - When `true`: writes `archived: true` in YAML frontmatter (preserving existing key casing if present).
    - When `false`: removes the `archived` frontmatter row (leaving active notes uncluttered).
- **Validation**:
  - Root `README.md` (`path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame`) MUST NOT be treated as archived even if `archived: true` is manually edited into its frontmatter, and `WorkspaceStore.setArchived(true, path:)` MUST reject root `README.md`.
  - Locked notes cannot be archived/unarchived via UI actions.

## 2. Indexed Archive State (`WorkspaceEntrySummary`)

Added fields on `WorkspaceEntrySummary`:

| Field | Type | Description |
| --- | --- | --- |
| `isDirectlyArchived` | `Bool` | `true` iff this note's own frontmatter has `archived: true` and it is not root `README.md`. |
| `archivedAncestorPath` | `String?` | Canonical path of the outermost directly archived ancestor whose companion directory contains this entry (nil if none). |
| `isArchived` *(computed)* | `Bool` | `isDirectlyArchived || archivedAncestorPath != nil`. |
| `displayTitle` *(computed)* | `String` | `isArchived ? "\(title) (Archived)" : title`. |

### Recursive Inheritance Rules (`WorkspaceIndex.assemble`)

1. **Companion directory ownership** (reusing `WorkspacePath.companionDirectory(for:)`):
   - `projects/gym/README.md` → `"projects/gym"` (owns all paths starting with `"projects/gym/"`).
   - `projects/gym.md` → `"projects/gym"` (owns all paths starting with `"projects/gym/"`).
   - `README.md` → `""` (never archivable; excluded from archive prefix map).
2. **Prefix boundary rule**:
   - Matching is strictly segment-delimited (`/`): `"projects/gym"` matches `"projects/gym/budget.md"` and `"projects/gym/sub/a.md"`, and NEVER matches `"projects/gym-2.md"` or `"projects/gym-equipment/README.md"`.
3. **Precedence**:
   - Ancestor archive always wins over descendant frontmatter (`archived: false` on a descendant has no effect when an ancestor is archived).
   - When multiple ancestors are directly archived (e.g., `a/README.md` and `a/b/README.md`), `archivedAncestorPath` resolves to the outermost archived ancestor (`a/README.md`) so the user is directed to the root cause that actually restores visibility.

## 3. Query Filter Mode (`ArchiveFilterMode`)

Added enum in `SavedViewModels.swift`:

```swift
enum ArchiveFilterMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case exclude // Default: omit all effectively archived items
    case include // Show active and archived items together
    case only    // Show only effectively archived items
}
```

Added property on `SavedView`:
- `var archived: ArchiveFilterMode = .exclude`
- Encoded under JSON key `"archived"` ONLY when `archived != .exclude` (omitted for default `.exclude` so existing Saved View JSON notes and CLI queries remain 100% backwards-compatible).
- When `extendsPath` is used on a Saved View, child views inherit the base view's `archived` mode unless explicitly overridden.

## 4. Sidebar Cache Signature (`WorkspaceSidebarTree.SidebarSignature`)

Added field:
- `let isDirectlyArchived: Bool`
- Ensures toggling `archived: true` on any note invalidates the cached sidebar tree immediately without scanning unaffected notes.

## 5. State Transitions

```text
Active (isDirectlyArchived = false, archivedAncestorPath = nil)
  ├── User archives note ─────────► Directly Archived (isDirectlyArchived = true)
  │                                  └── All descendants transition to Inherited Archived
  └── Ancestor is archived ───────► Inherited Archived (archivedAncestorPath = <ancestor>)

Directly Archived
  └── User unarchives note ───────► Active (if no ancestor is archived) or Inherited Archived

Inherited Archived
  └── Outermost archived ancestor unarchived ─► Active (or next archived ancestor if nested)
```
