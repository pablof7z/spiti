# Interface Contracts: Content-Less Directory Paths

**Feature**: `052-directory-paths`  
**Date**: 2026-12-17

## 1. Disk-Compatibility Boundary (`notes-peer` & `WorkspacePath.swift`)

- **Rule**: `README.md` translation is exclusively internal to `crates/notes-peer/src/logical_path.rs` and `apps/ios/Spiti/WorkspacePath.swift` (`LogicalPathCatalog`).
- **Contract**:
  - `LogicalPathCatalog.resolveStoragePath(forLogical: "/projects/spiti/Product")`:
    - Returns existing `projects/spiti/Product.md` if present.
    - Returns existing `projects/spiti/Product/README.md` if present and `Product.md` is absent.
    - Returns `projects/spiti/Product.md` if neither exists (never `projects/spiti/Product/README.md`).
  - `LogicalPathCatalog.isRoot(storagePath:)` / `logicalPath(forStorage:) == "/"`:
    - Sole way for app/UI code to test for workspace root (no `"README.md"` comparisons).
  - Enforced by `check-ios-guardrails.py` rule `no-readme-outside-path-layer`.

## 2. Direct Child Listing Contract (`WorkspaceIndex.directoryCards`)

```swift
func directoryCards(
    forDocumentPath documentPath: String,
    excludingLinkedInBody body: String? = nil,
    includeHidden: Bool = false
) -> [WorkspaceEntrySummary]
```

- **Inputs**:
  - `documentPath`: Storage path of any authored note or content-less directory (resolved through `pathCatalog`).
  - `body`: Optional Markdown body whose links (`.md`, extensionless logical, and `[[wikilink]]` with optional `|alias` / `#anchor`) suppress matching child cards by canonical logical path.
  - `includeHidden`: Whether hidden notes and hidden-only content-less directories are included.
- **Outputs**:
  - All direct visible non-archived, non-contact authored children under `companionDirectory(forStorage: documentPath)`, PLUS
  - All direct content-less child directories (common prefixes with ≥1 visible non-archived, non-contact descendant) whose logical path is NOT owned by any materialized entry in `pathCatalog`, addressed via `pathCatalog.resolveStoragePath(forLogical:)` (`<dir>.md`).
  - Sorted by `updatedAt` descending, then `title` ascending (`localizedCaseInsensitiveCompare`).

## 3. Navigation & Materialization Contract (`WorkspaceViews.swift`)

- Opening an unbacked path with non-empty `directoryCards(forDocumentPath:excludingLinkedInBody:nil, includeHidden: store.showHiddenPaths)`:
  - Synthesizes `# <DisplayName>\n\n- [<Child>](<relativeLink>)...` via `NoteMarkdown.synthesizedDirectoryBody`.
  - Sets `autoFocus: false` when navigated via link or sidebar.
  - Editing body or metadata (properties/icon) flushes buffered edits first (`editorFlushHandle.flush?()`), seeds from `metadataBaseSource(for:)`, and writes to `<path>.md` (never `<path>/README.md`).

## 4. CLI Listing Contract (`spiti ls`)

- Listing a logical parent path (`/projects/spiti`) includes both authored children and content-less child directory paths (`/projects/spiti/Product`), and listing `/projects/spiti/Product` lists `/projects/spiti/Product/Docs` without requiring any backing file for `Product`.
