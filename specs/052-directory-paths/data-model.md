# Data Model: Content-Less Directory Paths

**Feature**: `052-directory-paths`  
**Date**: 2026-12-17

## Entities

### 1. LogicalPath (Canonical Address)
- **Representation**: Leading-slash, extensionless path (`/`, `/projects/spiti`, `/projects/spiti/Product`, `/projects/spiti/Product/Docs/CLI`).
- **Owner**: `crates/notes-peer/src/logical_path.rs` (`LogicalPath`, `LogicalPathResolver`) bridged to Swift via `LogicalPathCatalog` in `apps/ios/Spiti/WorkspacePath.swift`.
- **Invariants**:
  - Case-insensitive segment equality (`Product` == `product`).
  - Never strips literal `.md` from a logical name (`050-unified-logical-paths` FR-006).
  - `/` is the sole root identifier (never `"README.md"` outside the disk-compatibility layer).

### 2. PathNodeKind (Authored vs. Content-Less Directory)
Every logical path addressable in navigation or child listings is in one of two states:

| State | Backed on Disk / Loro? | Title Source | Children |
| --- | --- | --- | --- |
| **Authored Note** | Yes (`<path>.md`, or external disk-compat `<path>/README.md`) | Explicit H1 / frontmatter title, falling back to final path segment | Direct authored children + direct content-less child directories |
| **Content-Less Directory** | No (only OS directories exist via `mkdir -p` for descendants) | Final path segment (`WorkspacePath.displayName`) | Direct authored children + direct content-less child directories (at least 1 visible descendant) |

### 3. DirectoryChildCard (Projected Child Entry)
Produced by `WorkspaceIndex.directoryCards(forDocumentPath:excludingLinkedInBody:includeHidden:)`:
- `logicalPath`: Canonical logical path (e.g., `/projects/spiti/Product`).
- `storagePath`: Resolved via `LogicalPathCatalog.resolveStoragePath(forLogical:)` (`projects/spiti/Product.md` when content-less; existing storage path when authored).
- `title`: Authored note title or path-derived display name (`Product`).
- `updatedAt`: Authored note's `updatedAt`, or max `updatedAt` across visible descendants for a content-less directory.
- `isHidden`: Authored note's `isHidden`, or `true` iff all visible descendants are hidden when `includeHidden == true`.

## State Transitions

1. **Create leaf under missing ancestors** (`/Product/Docs/CLI`):
   - Disk mirror runs `create_dir_all("projects/spiti/Product/Docs")` and writes `projects/spiti/Product/Docs/CLI.md`.
   - `/projects/spiti/Product` and `/projects/spiti/Product/Docs` transition from *Absent* → *Content-Less Directory* automatically (zero extra files written).
2. **Author content or metadata on a Content-Less Directory** (`/Product`):
   - Editor flushes pending input; `metadataBaseSource(for:)` preserves synthesized `# Product` + child links if body is empty.
   - Persists to `pathCatalog.resolveStoragePath(forLogical: "/projects/spiti/Product")` → `projects/spiti/Product.md`.
   - `/projects/spiti/Product` transitions from *Content-Less Directory* → *Authored Note*.
3. **Move or delete last descendant under a Content-Less Directory** (`/Product/Docs/CLI` moved/deleted):
   - `/projects/spiti/Product/Docs` and `/projects/spiti/Product` have 0 remaining descendants and no authored file → transition from *Content-Less Directory* → *Absent* automatically.
   - If `/projects/spiti/Product` was already an *Authored Note*, it remains an *Authored Note* with 0 children.
