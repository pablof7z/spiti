# Feature Specification: Forest & Hoisted Sidebar Navigation

**Feature Branch**: `feat/forest-hoist-navigation`

**Created**: 2026-12-22

**Status**: Draft

**Input**: User description: "Forest + hoisted sidebar navigation redesign for Spiti+: (1) Forest + designated start page retiring /README.md (migrate existing /README.md -> /home and store group's default start page in group settings, new groups start with /home; top-level pages /home, /books, /contacts, /journal are peer roots in a forest rather than children of /); (2) Flat top-level sidebar at rest keeping Pinned + Notes sections, where Notes shows only a flat depth-1 list of top-level roots with no subtrees or disclosure triangles; (3) Auto-hoisted subtree when inside a container: entering a top-level container (e.g. Books) or jumping to a descendant via Search or a wikilink auto-hoists the Notes section to that top-level container with a breadcrumb header (GroupName > Books, where tapping GroupName de-hoists back to the flat top-level forest) while keeping Pinned visible above, rendering the normal expandable tree of Books's children directly under that header without indenting them under a redundant Books row."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Forest Model & Designated Start Page (Priority: P1)

A household member opens a workspace (either a brand-new group or an existing group that previously had a synthetic root page). Instead of treating every top-level page as a child of a special root document, all top-level pages (`Home`, `Books`, `Contacts`, `Journal`, …) are peer roots in a forest, and the group's settings specify which page opens by default (defaulting to `Home`).

**Why this priority**: Retiring the synthetic root document is the foundational data and navigation model change. Without peer top-level roots and a configurable start page, the flat top-level sidebar and container hoisting cannot work cleanly without special-case root exceptions.

**Independent Test**: Can be fully tested by opening a newly created group (verifying it starts on `/home` with `/home` persisted as the group's start page), opening an existing group with a legacy root document (verifying automatic migration to `/home` while preserving content and history), and navigating to top-level pages as equal peers.

**Acceptance Scenarios**:

1. **Given** a newly created household group, **When** a member opens it for the first time, **Then** the group's designated start page is `/home`, `/home` is presented as the initial page, and `/home` appears as a normal top-level peer in the forest.
2. **Given** an existing household group containing a legacy root document (`README.md`) and no `/home` page, **When** the workspace loads or migrates, **Then** the legacy root document is migrated to `/home` with its content preserved and the group's start page is set to `/home`.
3. **Given** an existing household group where both a legacy root document and `/home` already exist, **When** migration runs, **Then** no user content is overwritten or lost; the legacy document is preserved under a non-colliding top-level page name and the start page resolves cleanly to `/home`.
4. **Given** a group whose start page is configured to another page (e.g., `/dashboard`), **When** a member opens the group or triggers "Go Home", **Then** the app opens `/dashboard` rather than hardcoding `/home` or a synthetic root.
5. **Given** a group where the configured start page was deleted or renamed, **When** the member opens the group, **Then** the app falls back gracefully to the first available top-level page (or empty-workspace guidance if no pages exist) without crashing or recreating a synthetic root document.

---

### User Story 2 - Flat Top-Level Sidebar at Rest (Priority: P1)

A household member views the sidebar at rest (when not inside a top-level container). The sidebar keeps its `Pinned` and `Notes` sections, and `Notes` displays only a clean, flat list of top-level pages (`Home`, `Books`, `Contacts`, `Journal`, …) with no nested subtrees and no disclosure triangles.

**Why this priority**: Eliminating deep nested trees at the workspace root is the primary visual and cognitive simplification of the redesign.

**Independent Test**: Can be fully tested by opening a workspace with multi-level folders and verifying that at rest, the `Notes` section shows only depth-1 top-level items with no disclosure chevrons or indented children, while `Pinned` remains visible above it.

**Acceptance Scenarios**:

1. **Given** a workspace with top-level pages (`Home`, `Books`, `Contacts`, `Journal`) where `Books` contains multiple levels of nested child pages, **When** the member is viewing a leaf top-level page such as `Home` (unhoisted), **Then** the `Notes` section lists only the depth-1 top-level items (`Home`, `Books`, `Contacts`, `Journal`) with no disclosure triangles and no visible descendants.
2. **Given** the sidebar is at rest, **When** the member inspects the sidebar sections, **Then** `Pinned` appears above `Notes`, and pinned items remain accessible and interactive.
3. **Given** a top-level leaf page (one with no children, such as `Home`), **When** the member taps it in the flat `Notes` list, **Then** that page opens in the detail pane and the sidebar remains unhoisted in the flat top-level forest view.

---

### User Story 3 - Auto-Hoisted Subtree with Group Breadcrumb Header (Priority: P1)

When a household member enters a top-level container (such as `Books`)—either by tapping `Books` in the flat `Notes` list, tapping a pinned descendant, or jumping to a descendant via Search or a wikilink—the `Notes` section automatically hoists to that top-level container. The `Notes` header becomes a breadcrumb showing `<Group Name> > Books`, `Pinned` stays visible above it, and directly beneath the header the sidebar renders the normal expandable tree of `Books`'s children without indenting them under a redundant `Books` row. Tapping `<Group Name>` de-hoists back to the flat top-level forest; tapping `Books` opens the `Books` container page itself.

**Why this priority**: Auto-hoisting is the core navigation mechanic that lets members navigate deep hierarchies cleanly without cluttering the top-level sidebar.

**Independent Test**: Can be fully tested by (a) tapping `Books` from the flat sidebar and verifying auto-hoist to `Personal > Books` with its children at depth 0 (expandable if they have sub-children), (b) jumping from `Home` directly to `Books/Tools for conviviality` via wikilink or Search and verifying auto-hoist + auto-expansion + selection, and (c) tapping `Personal` in the breadcrumb to de-hoist back to the flat top-level forest.

**Acceptance Scenarios**:

1. **Given** the sidebar is at rest in group `Personal` and `Books` has child pages (`Journal`, `Tools for conviviality`), **When** the member taps `Books` in `Notes`, **Then** `Books` opens in the detail pane, `Pinned` stays visible above `Notes`, the `Notes` section header displays `Personal > Books`, and directly under it `Journal` and `Tools for conviviality` render as a normal expandable tree starting at depth 0 (without a redundant `Books` row).
2. **Given** the member is viewing `Home` (unhoisted), **When** the member jumps to `Books/Reading/Tools for conviviality` via Search or a wikilink, **Then** the `Notes` section automatically hoists to `Personal > Books`, expands intermediate folders (`Reading`), and selects `Tools for conviviality`.
3. **Given** the `Notes` section is hoisted to `Personal > Books`, **When** the member taps `Personal` in the breadcrumb header, **Then** the `Notes` section de-hoists back to the flat depth-1 top-level forest view (`Notes` header, top-level items only, no disclosure triangles) without losing the currently open document.
4. **Given** the `Notes` section is hoisted to `Personal > Books` while viewing a child page `Tools for conviviality`, **When** the member taps `Books` in the breadcrumb header, **Then** the `Books` container page itself opens in the detail pane while staying hoisted in `Personal > Books`.
5. **Given** the `Notes` section is hoisted to `Personal > Books`, **When** the member navigates to a different top-level container `Projects` (or one of its descendants) via a pinned item, wikilink, or Search, **Then** the `Notes` section smoothly re-hoists to `Personal > Projects`.
6. **Given** the `Notes` section is hoisted to `Personal > Books`, **When** the member navigates to a top-level leaf page (e.g., `Home`) via `Pinned`, wikilink, or Search, **Then** the `Notes` section de-hoists back to the flat top-level forest view.

---

### Edge Cases

- **Empty container at top level**: A top-level page with no children is a leaf and does not hoist when opened; if a child is later added under it, it becomes a container and hoists on entry.
- **Last child deleted while hoisted**: If all children of a currently hoisted top-level container are deleted or moved out, the sidebar gracefully de-hoists back to the flat top-level forest instead of showing an empty hoisted tree.
- **Hoisted container renamed or moved**: If the currently hoisted top-level container is renamed, the hoist follows the renamed path and updates the breadcrumb title. If it is moved inside another top-level container, the hoist re-anchors to the new top-level container.
- **Custom multi-root layouts**: When a custom multi-root workspace layout is active, it continues to project its configured roots cleanly without crashing; auto-hoisting applies to the default workspace forest.
- **Unseen change indicators while unhoisted**: In the flat top-level `Notes` list, a top-level container with unseen changes in any of its descendants shows the descendant unseen indicator, since its children are not expanded in the flat view.
- **Manual de-hoist stability**: When a member taps `<Group Name>` to de-hoist while still viewing a descendant of `Books`, the sidebar stays unhoisted in the flat top-level view until the member navigates to a different container or explicitly enters `Books` again.
- **Long group or container names & Accessibility Dynamic Type**: Breadcrumb headers (`<Group Name> > <Container>`) truncate cleanly without clipping or overlapping controls at both standard and Accessibility Dynamic Type sizes.
- **CLI & Sync compatibility**: Existing workspaces synced across peers migrate `README.md` → `/home` idempotently without duplicate notes or sync conflicts; CLI commands that target the start page or top-level pages work cleanly with the forest model.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The workspace model MUST represent top-level pages as peer roots in a forest rather than children of a synthetic root document.
- **FR-002**: Group settings (synced across household devices) MUST store an optional `start_page` logical path identifying the group's default landing page, defaulting to `/home` for new groups.
- **FR-003**: Existing workspaces that contain a legacy root `README.md` MUST migrate it idempotently to `/home` (preserving document content and avoiding overwrite if `/home` already exists) and record `/home` as the group's `start_page` when unset.
- **FR-004**: Opening a group or invoking "Go Home" MUST open the group's resolved `start_page`, falling back cleanly to the first available top-level page if the configured start page no longer exists.
- **FR-005**: The sidebar MUST preserve its `Pinned` and `Notes` sections.
- **FR-006**: When unhoisted (at rest), the `Notes` section MUST display only a flat depth-1 list of top-level pages with no nested children and no disclosure triangles.
- **FR-007**: Entering any top-level container (a top-level page that has children)—whether by tapping it in `Notes`, tapping a pinned item, following a wikilink, or jumping via Search/Launcher—MUST automatically hoist the `Notes` section to that top-level container.
- **FR-008**: When hoisted, the `Notes` section MUST keep `Pinned` visible above it, display a breadcrumb header in the form `<Group Name> > <Container Title>` (with the container's icon when present), and render the container's children as a normal expandable tree starting at depth 0 (without a redundant row for the container itself).
- **FR-009**: In the hoisted breadcrumb header, tapping `<Group Name>` MUST de-hoist the `Notes` section back to the flat top-level forest view, and tapping `<Container Title>` MUST open the container page itself while remaining hoisted.
- **FR-010**: Navigating to a top-level leaf page (no children) MUST de-hoist the `Notes` section back to the flat top-level forest view; navigating to a different top-level container or its descendant MUST re-hoist to that top-level container.
- **FR-011**: Unseen change indicators on top-level containers in the flat unhoisted `Notes` list MUST reflect unseen descendants so changes inside collapsed containers remain discoverable.
- **FR-012**: Drag-and-drop and context-menu operations in the sidebar (moving notes into/out of containers, pinning/unpinning, creating child notes) MUST work consistently in both unhoisted flat mode and hoisted subtree mode.

### Key Entities

- **Group Start Page (`start_page`)**: A synced group-level setting storing the logical path of the workspace's default landing page (e.g., `/home`).
- **Top-Level Forest Root**: Any depth-1 page in the workspace (`Home`, `Books`, `Contacts`, `Journal`, …), either a leaf (no children) or a container (has one or more children).
- **Sidebar Hoist Context**: The active top-level container to which the `Notes` section is currently scoped, carrying the group display name, the hoisted container's identity/title/icon, and its immediate child tree.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of newly created groups open directly to `/home` with `/home` stored as `start_page` and zero synthetic `README.md` files created.
- **SC-002**: 100% of migrated workspaces with a legacy `README.md` preserve its exact content under `/home` (or a non-colliding top-level page if `/home` already existed) with zero data loss across repeated loads.
- **SC-003**: At rest (unhoisted), the sidebar `Notes` section renders strictly depth-1 rows (0 disclosure triangles, 0 indented descendants) regardless of workspace depth.
- **SC-004**: Entering any top-level container or jumping to any descendant via wikilink or Search hoists the `Notes` section to `<Group Name> > <Container>` in a single navigation step, with children rendered at depth 0 and `Pinned` preserved above.
- **SC-005**: Tapping `<Group Name>` in the hoist breadcrumb returns to the flat top-level forest in a single tap without losing the active document.

## Assumptions

- **Scope fence with sibling branch**: A sibling branch (`feat/remove-scope-banner-and-sidebar-search`) is independently removing `OutOfScopeBannerView` and the sidebar `Search` item. This specification and its implementation avoid modifying those surfaces unless strictly required to keep the branch compiling cleanly.
- **Hoist granularity**: Auto-hoisting always scopes to the **top-level** (depth-1) container containing the active page (e.g., `Personal > Books`), and inside that hoisted container, nested folders expand normally as an indented tree.
- **Folder index files**: Subfolder `README.md` files (e.g., `books/README.md` backing `/books` when `books.md` does not exist) remain supported by the path resolver; only the synthetic workspace-root `/README.md` super-root is retired.
- **Platform scope**: Primary delivery covers the shared Rust workspace/path/settings layer (`crates/notes-peer`, `crates/spiti-host`) and the Apple (iOS/iPadOS/Mac Catalyst) app (`apps/ios/Spiti`). Android guardrails are checked if any shared Rust/Android boundary is touched.
