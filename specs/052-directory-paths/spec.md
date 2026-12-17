# Feature Specification: Content-Less Directory Paths

**Feature Branch**: `052-directory-paths`  
**Created**: 2026-12-17  
**Status**: Draft  
**Input**: User description: "When a note is created at a nested path like `/non-existent-path/path1/something`, the intermediate paths `/non-existent-path` and `/non-existent-path/path1` exist automatically as content-less directory paths (no content file and never `README.md`). Opening any such path shows its path-derived title and its children (never an empty placeholder page), and its parent's list includes it as a child."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Opening Any Intermediate Path Shows Title and Children (Priority: P1)

As a household member browsing a workspace, when a note exists at a nested path such as `/projects/spiti/Product/Docs/CLI` and intermediate paths `/projects/spiti/Product` and `/projects/spiti/Product/Docs` have no content of their own, opening `/projects/spiti/Product` displays the heading `Product` (derived from the path name) and lists its direct child `Docs`, rather than showing an empty page with a blank `Title` placeholder.

**Why this priority**: Opening a visible folder in the sidebar and landing on a completely blank page breaks basic navigation and makes nested structure look broken or empty.

**Independent Test**: Create a workspace containing only `/projects/spiti` and `/projects/spiti/Product/Docs/CLI`. Navigate to `/projects/spiti/Product` and verify the page displays the title `Product` and lists `Docs`; click `Docs` and verify it displays `Docs` and lists `CLI`.

**Acceptance Scenarios**:

1. **Given** a note exists at `/projects/spiti/Product/Docs/CLI` and neither `/projects/spiti/Product` nor `/projects/spiti/Product/Docs` has authored content, **When** a user opens `/projects/spiti/Product`, **Then** the page displays the title `Product` and lists `Docs` as a navigable child.
2. **Given** the same workspace, **When** a user opens `/projects/spiti/Product/Docs`, **Then** the page displays the title `Docs` and lists `CLI` as a navigable child.
3. **Given** a user clicks `Docs` from `/projects/spiti/Product`, **When** the `Docs` page opens, **Then** it opens in normal viewing mode without unexpectedly activating text-editing focus on an empty placeholder.

---

### User Story 2 - Parent Lists Include Child Directory Paths Automatically (Priority: P1)

As a household member viewing a parent page such as `/projects/spiti`, I want its child list to include child directory paths like `Product` even when `Product` has no authored content of its own, so that the page's child list matches the sidebar hierarchy and nothing disappears between views.

**Why this priority**: A parent page whose child list omits an entire branch (`Product`) contradicts the sidebar and hides real work stored underneath that branch.

**Independent Test**: In a workspace containing `/projects/spiti` and `/projects/spiti/Product/Docs/CLI`, open `/projects/spiti` and verify `Product` appears in its child list and navigates to `/projects/spiti/Product` when clicked.

**Acceptance Scenarios**:

1. **Given** `/projects/spiti` exists and `/projects/spiti/Product/Docs/CLI` is created underneath it, **When** a user views `/projects/spiti`, **Then** `Product` appears in `/projects/spiti`'s child list alongside any direct child notes.
2. **Given** `/projects/spiti` already contains a link to `/projects/spiti/Product`, **When** the user views `/projects/spiti`, **Then** `Product` is not duplicated in the child list.
3. **Given** a sibling branch `/projects/spiti-extra/Notes` exists, **When** a user views `/projects/spiti`, **Then** `spiti-extra` does not appear under `/projects/spiti`.

---

### User Story 3 - Creating Deep Paths Never Creates Empty Content Files or `README.md` (Priority: P1)

As a household member or AI agent creating a note at `/non-existent-path/path1/something`, I want the intermediate paths `/non-existent-path` and `/non-existent-path/path1` to exist purely as directory structure with no authored content of their own, so that creating a deep note does not litter the workspace with empty files or `README.md` stubs and offline concurrent creations under the same folder merge cleanly without conflicts.

**Why this priority**: Auto-generating dummy content files or `README.md` files violates the unified logical-path contract and causes merge conflicts when two devices independently add notes under a new directory.

**Independent Test**: Create `/non-existent-path/path1/something` on one device and `/non-existent-path/path2/other` on another offline device. Verify no empty content files or `README.md` files were created for `/non-existent-path`, `/non-existent-path/path1`, or `/non-existent-path/path2`; after sync, verify `/non-existent-path` cleanly displays both `path1` and `path2` with zero merge conflicts.

**Acceptance Scenarios**:

1. **Given** `/non-existent-path` does not exist, **When** a user or tool creates `/non-existent-path/path1/something`, **Then** `/non-existent-path` and `/non-existent-path/path1` exist as content-less directory paths and no `README.md` or empty Markdown file is created for either ancestor.
2. **Given** Device A creates `/Product/Docs/CLI` offline and Device B creates `/Product/Specs/API` offline, **When** both devices sync, **Then** `/Product` resolves cleanly with zero text conflicts and lists both `Docs` and `Specs`.
3. **Given** a user opens the content-less path `/Product` and later chooses to type prose or set properties/icon on it, **When** the edit is saved, **Then** `/Product` becomes a normal authored note at logical path `/Product` (never creating `Product/README.md`) while keeping its children (`Docs`, `Specs`) visible.

---

### User Story 4 - Consistent Behavior Across App, Search, and CLI (Priority: P2)

As a household member or agent using Spiti+ across iOS, Mac, Android, and CLI, I want content-less directory paths to behave consistently everywhere—appearing in hierarchy trees and parent listings, staying excluded from content-only collections (such as contacts, archived views, or hidden-path views when hidden paths are off), and disappearing cleanly if their last child is removed.

**Why this priority**: Consistent filtering and lifecycle rules prevent ghost folders from leaking into contacts, archived lists, or hidden scopes.

**Independent Test**: Create subtrees containing only contacts, only archived notes, and only hidden notes under separate unbacked directories. Verify none of those directories appear in default parent listings; verify moving or deleting the last note under a content-less directory removes the empty directory from listings.

**Acceptance Scenarios**:

1. **Given** `/projects/spiti/People/alice` is a contact and no non-contact notes exist under `/projects/spiti/People`, **When** a user views `/projects/spiti`, **Then** `People` does not appear as a regular child directory.
2. **Given** all notes under `/projects/spiti/Old` are archived, **When** a user views `/projects/spiti` with archived items hidden, **Then** `Old` does not appear in `/projects/spiti`'s child list.
3. **Given** all notes under `/views/board` are hidden, **When** a user views `/` with hidden paths off, **Then** `views` does not appear; **When** hidden paths are turned on, **Then** `views` appears and opening `/views` lists `board`.
4. **Given** `/Product/Docs/CLI` is the only note under `/Product` and `/Product` has no authored content, **When** `CLI` is moved to `/Archive/CLI` or deleted, **Then** `/Product/Docs` and `/Product` no longer appear in parent listings or the sidebar.

---

### Edge Cases

- **Mixed-case ancestor segments**: If `/Product/Docs/CLI` and `/product/Specs/API` both exist, `/Product` appears once (case-insensitively collapsed), listing both `Docs` and `Specs`.
- **Authored note with child directory**: If `/Roadmap` is already an authored note and `/Roadmap/Q1` exists underneath it, `/Roadmap` is already owned by that authored note—no duplicate or phantom directory entry is emitted, even if `/Roadmap` is already linked, archived, hidden, or a contact.
- **External `README.md` compatibility**: If an external tool placed `Product/README.md` on disk (with no `Product.md`), the disk-compatibility layer maps it to `/Product` as an authored note; no other layer treats `README.md` as special or constructs `.../README.md` paths.
- **Metadata edits on a content-less path**: Adding a frontmatter property or custom icon to a content-less directory path must materialize `/Product` cleanly without wiping out its title or children, and must flush any in-progress typing first.
- **Open view when last child vanishes**: If a user has a content-less directory path open in a pane or tab and its last descendant is moved or deleted from another device or CLI, the app handles the vanished directory gracefully without crashing or trapping the user.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Creating a note at any nested logical path (e.g., `/a/b/c`) MUST automatically establish every missing intermediate path (`/a`, `/a/b`) as a content-less directory path without creating empty content files or `README.md` files for those ancestors.
- **FR-002**: Every parent listing and hierarchy view MUST treat content-less directory paths that have at least one visible child as direct children of their parent path, using the path's canonical logical address.
- **FR-003**: Opening a content-less directory path MUST display its path-derived title (the final path segment formatted for display) and its direct visible children, rather than an empty editor placeholder.
- **FR-004**: Opening a content-less directory path via sidebar or child link MUST open in normal viewing state without forcibly focusing an empty text cursor.
- **FR-005**: Authoring content or metadata (such as properties or an icon) on a content-less directory path MUST persist it as a normal note at that logical path (using the standard `<path>.md` disk representation, never `<path>/README.md`) while preserving its heading and child list.
- **FR-006**: Deduplicating existing links in a parent note MUST recognize all link forms pointing to a child logical path (standard relative links, extensionless logical links, and wikilinks with optional aliases or anchors) so no duplicate child links are added.
- **FR-007**: Directory-path matching MUST compare full path segments case-insensitively, collapsing mixed-case duplicates into a single logical directory and never matching partial segment-name prefixes.
- **FR-008**: A content-less directory path MUST be omitted from default parent listings when all of its descendants are excluded by the active visibility rules (contacts-only, archived-only, or hidden-only when hidden paths are off), and MUST disappear automatically when its last descendant is moved or deleted.
- **FR-009**: `README.md` handling MUST remain strictly isolated inside the disk-compatibility path translation layer; no UI, index, sidebar, scope, or child-listing logic may construct, branch on, or special-case `README.md`.

### Key Entities

- **Logical Path**: The single canonical extensionless slash-prefixed address of any node in a workspace (e.g., `/`, `/projects/spiti`, `/projects/spiti/Product`, `/projects/spiti/Product/Docs/CLI`).
- **Content-Less Directory Path**: A logical path that has no authored document of its own and exists because one or more descendant paths live beneath it. It has a path-derived display title, zero authored body content, and one or more direct child paths.
- **Authored Note Path**: A logical path backed by persisted user content (prose, checklist, properties, or icon), which may also have direct child paths.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening any intermediate directory path at any nesting depth (1, 2, or 3+ levels above a leaf note) displays its path-derived title and direct children on 100% of navigations, with zero blank `Title`-placeholder screens.
- **SC-002**: Every parent page's child list matches the sidebar tree's visible direct children (both authored notes and content-less directory paths) with 0 missing branches and 0 duplicate entries.
- **SC-003**: Creating a nested note N levels deep creates exactly 1 content file (the leaf note) and 0 empty ancestor or `README.md` files.
- **SC-004**: Concurrent offline creation of sibling sub-branches under the same new directory converges with 0 merge conflicts and displays all sub-branches after sync.
- **SC-005**: Zero UI, sidebar, index, or scope components outside the disk-compatibility path layer reference or construct `README.md`.

## Assumptions

- **Direct children on directory pages**: Opening `/projects/spiti/Product` lists its direct child `/projects/spiti/Product/Docs` (matching the sidebar hierarchy and `/projects/spiti` listing `Product`), rather than flattening arbitrary deeper descendants directly onto `Product`.
- **No persistence for empty content-less directories**: Because a content-less directory has no authored content, moving or deleting its last descendant removes it from the tree automatically; if a user wants a folder to persist with no children, adding content or metadata turns it into an authored note.
- **Scope**: This specification builds directly on `050-unified-logical-paths` and applies uniformly across Spiti+ apps (iOS, Mac, Android) and the `spiti` CLI.
