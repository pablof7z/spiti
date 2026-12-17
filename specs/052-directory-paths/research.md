# Phase 0 Research: Content-Less Directory Paths

**Feature**: `052-directory-paths`  
**Date**: 2026-12-17

## Decision 1: Represent Unbacked Directories as Content-Less Logical Paths (Never Auto-Created `README.md` or Empty Files)

- **Decision**: Creating `/non-existent-path/path1/something` writes only `non-existent-path/path1/something.md` (creating intermediate OS directories via `mkdir -p` / `create_dir_all` on disk). Intermediate paths `/non-existent-path` and `/non-existent-path/path1` exist purely as **content-less logical paths** derived from descendant prefixes—with no empty `.md` file and no `README.md` file created on disk or in Loro.
- **Rationale**:
  - Satisfies `050-unified-logical-paths` FR-003 (never auto-create `README.md`).
  - Eliminates offline CRDT merge conflicts when two devices independently create `/Product/Docs/CLI` and `/Product/Specs/API`: neither device writes a `/Product` document, so `/Product` merges cleanly with zero text conflicts and lists both `Docs` and `Specs`.
  - Keeps on-disk Markdown folders clean for external tools (Obsidian, Git, Finder).
- **Alternatives considered**:
  - *Write-time autovivification of empty `.md` / `README.md` files*: Rejected because it litters the vault and Loro catalog with empty placeholder documents, violates FR-003 when creating `README.md`, and creates concurrent-write conflicts when two offline peers add sibling subtrees under a new folder.
  - *Synthesizing fake `<dir>/README.md` paths in `WorkspaceIndex.directoryCards`*: Rejected because it leaks `README.md` out of the disk-compatibility boundary and causes future edits on `/Product` to write `Product/README.md` instead of `Product.md`.

## Decision 2: Isolate `README.md` Exclusively Inside the Path↔Disk Compatibility Layer

- **Decision**: All `README.md` special-casing (`is_readme`, `README.md` fallback when `<dir>.md` is absent) lives exclusively inside `crates/notes-peer/src/logical_path.rs` and its Swift bridge `apps/ios/Spiti/WorkspacePath.swift` (`LogicalPathCatalog`). No UI, sidebar, index, scope, Kanban, or Saved View file may reference `README.md`, `isReadme`, `rootReadme`, or `forReadmePath`.
- **Rationale**: Prevents agents and new features from propagating `README.md` assumptions across the app. Enforced mechanically via `no-readme-outside-path-layer` in `apps/ios/scripts/check-ios-guardrails.py`.
- **Alternatives considered**:
  - *Convention-only docs*: Rejected because existing `README.md` references in `WorkspaceSidebarTree.swift` and `WorkspaceIndex.swift` repeatedly misled agents into copying the pattern.

## Decision 3: Resolve Unbacked Directory Targets via `LogicalPathCatalog.resolveStoragePath(forLogical:)` (`<dir>.md`)

- **Decision**: Whenever an unbacked directory path `/projects/spiti/Product` is navigated to, linked from its parent, or materialized on first edit/property change, its target storage path is obtained from `LogicalPathCatalog.resolveStoragePath(forLogical: "/projects/spiti/Product")`, which returns `projects/spiti/Product.md` (or `projects/spiti/Product/README.md` only if an external tool already placed that file on disk).
- **Rationale**:
  - Guarantees that typing prose or setting a property/icon on `/projects/spiti/Product` writes `projects/spiti/Product.md` (matching `050-unified-logical-paths` FR-003).
  - Keeps relative links written on disk (`[Product](Product.md)`) portable for external Markdown editors and consistent with `LogicalPathResolver.resolve_markdown_link`.
  - Automatically handles external `Product/README.md` files without any `README.md` logic in Swift UI code.
- **Alternatives considered**:
  - *Addressing unbacked directories by `dir:<path>` pseudo-IDs in `WorkspaceViews`*: Rejected as unnecessary indirection; `LogicalPathCatalog` already maps `/projects/spiti/Product` deterministically to `projects/spiti/Product.md`.

## Decision 4: Single Segment-Based Child Enumeration Shared Across Sidebar, `directoryCards`, and CLI

- **Decision**: Compute direct child logical paths (both authored notes and content-less child directories) via full-segment case-insensitive prefix matching over `LogicalPathCatalog` + visible workspace entries:
  - Suppress any content-less candidate segment if *any* materialized note in `pathCatalog` already owns that logical path (even if that note is already linked, archived, hidden, or a contact).
  - Collapse mixed-case ancestor segments case-insensitively (`Product/` + `product/` → single `/Product`).
  - Omit content-less directories whose descendants are all filtered out (contact-only, archived-only, or hidden-only when `includeHidden == false`).
  - Deduplicate parent links across all link syntaxes (`.md` relative links, extensionless logical links, and `[[wikilink]]` / `[[wikilink|alias]]` / `[[wikilink#anchor]]`) by comparing canonical logical paths.
- **Rationale**: Ensures `Spiti+` child lists, `Product` generated directory pages, sidebar tree nodes, and CLI `ls` agree 100% on what children exist under any path.
- **Alternatives considered**:
  - *Adding synthetic entries to `WorkspaceIndex.entries`*: Rejected because `entries` backs Saved Views, Kanban, Todos, Calendar, Search, Contacts, and Tag counts—injecting synthetic entries would pollute content-only views.

## Decision 5: Native UI Reuse (Zero Custom Chrome)

- **Decision**: Reuse existing native SwiftUI/UIKit surfaces unchanged (`SegmentedNoteEditor`, `NativeEditableLinkListCollectionView` backed by `UICollectionView` compositional list layout, `WorkspaceSidebarDrawerView`, `NotePropertiesView`). Only fix focus behavior (`autoFocus: false` when opening a content-less directory) and metadata materialization (`editorFlushHandle.flush?()` + `metadataBaseSource(for:)`).
- **Rationale**: Meets Apple HIG and `speckit-native-ui-audit-plan` requirements with zero new custom controls.
