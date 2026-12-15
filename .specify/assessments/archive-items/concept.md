# Concept: Archive Items (Recursive Soft-Hide)

- **Slug**: archive-items
- **Created**: 2026-12-15
- **Recommended option**: Option A — Recursive Frontmatter Archive with Unified Default Filtering

## Options

### Option A — Recursive Frontmatter Archive with Unified Default Filtering
- **Sketch**: Any note (except root `README.md`) can carry `archived: true` in YAML frontmatter, and archiving a note recursively archives every descendant under its companion directory path. All everyday Spiti+ surfaces—Sidebar tree, Search, Saved Views, Kanban, Todos, Calendar, Contacts, Quick Open, Link Autocomplete, Pinned/Recent, Directory Cards, Markdown read-view link lists, and CLI `spiti search`—skip archived items by default. Swiping left on a link row (such as in `Projects`) offers `Archive` alongside `Remove`; archiving marks the target note `archived: true` and hides its row in read view while keeping the link line in Markdown source so unarchiving restores it intact. Search and Saved Views gain an explicit archive filter (`Exclude archived` default, `Include archived`, `Only archived`) so users can find, inspect, and unarchive items on demand; note menus and properties also offer `Archive` / `Unarchive`.
- **Appetite**: medium
- **Trade-offs**: Delivers clean, uncluttered active views across every user-facing surface and `spiti search` with zero file moves and full Markdown portability. Sacrifices `spiti list` CLI parity (which remains a raw file-path listing for now) and introduces a deliberate read-vs-edit difference on hand-written link lists (archived links are hidden in read view but remain in edit mode).
- **Rabbit holes**: Edge cases around recursive inheritance (e.g. a child explicitly setting `archived: false` under an archived parent, or archiving a folder that has no `README.md`), keeping `WorkspaceSidebarTree` and `WorkspaceIndex` incremental caches fast when a parent's archive flag flips, and ensuring no single surface (like Todos, Calendar, or unread badges) leaks archived items.

### Option B — Full-Stack Archive Parity (Dedicated Archive Browser + CLI `spiti list`)
- **Sketch**: Everything in Option A, plus two additions: (1) an in-place "Show archived" affordance in browse surfaces (such as a collapsed footer in folders/link lists or a built-in Archived view in the sidebar) so users can inspect and unarchive items without building a Search filter, and (2) Rust-side archive awareness in `spiti list` (skipping archived paths by default with `--include-archived` / `--archived-only`) so shell scripts and agents using `spiti list` see the same default set as the app.
- **Appetite**: medium to large
- **Trade-offs**: Maximizes discoverability of archived items and guarantees identical default filtering across UI, `spiti search`, and `spiti list`. Costs noticeably more scope and ongoing maintenance because the Rust daemon must mirror Swift's companion-directory archive inheritance rules and read frontmatter on list calls, and browse views gain extra UI chrome.
- **Rabbit holes**: Duplicating path-inheritance and frontmatter-parsing rules between Swift and Rust (risk of subtle drift), daemon performance regressions on `spiti list` for large workspaces, and visual clutter from "Show archived" controls on every list.

### Option C — Query-Only Archive (Dim Instead of Hide in Hand-Written Lists & Sidebar)
- **Sketch**: Add `archived: true` with recursive path inheritance to the index and query engine so archived items are excluded by default from Search, Saved Views, Kanban, Todos, Calendar, Contacts, and Quick Open (with an explicit include-archived filter). However, hand-written Markdown link lists (like `Projects`) and the Sidebar do *not* hide archived links—they either dim them with an "Archived" pill or sort them to the bottom—so Markdown read view stays 1:1 with Markdown source and archived items remain directly tappable in place to unarchive.
- **Appetite**: small
- **Trade-offs**: Fastest to ship, zero read-vs-edit discrepancy in Markdown notes, and effortless in-place unarchiving. Fails to fully clear finished items out of `Projects` and the Sidebar tree, which is the exact screen that triggered the request.
- **Rabbit holes**: Visual clutter when a `Projects` note accumulates dozens of archived rows over time; inconsistent mental model where "archived" hides an item in Search and Todos but still shows it in `Projects` and Sidebar.

## Recommendation

Recommend **Option A — Recursive Frontmatter Archive with Unified Default Filtering**.

It directly delivers every goal in the problem definition—one-swipe archiving on list rows, recursive path-based hiding across listings/search/filters, portable plain-Markdown `archived: true` state, zero broken links, and explicit opt-in discovery via Search/Saved Views—within a bounded `medium` appetite. Option C leaves archived clutter on the exact `Projects` screen that prompted the ask, while Option B's Rust `spiti list` scanning and extra browse chrome can be added cleanly later if real usage shows a need.

## Out of Scope (for the recommended option)

- Permanent deletion, trash retention, or auto-purge timers.
- Per-user or per-device private archive/mute state.
- Moving or renaming files on disk into an `archived/` folder.
- Archiving the workspace root (`README.md`).
- Filtering `spiti list` in the Rust daemon (remains a raw path listing; `spiti search` inherits archive filtering automatically via `spiti-search-engine`).
- Dedicated "Show archived" inline toggles inside Markdown link lists or Sidebar (rely on Search / Saved Views archive filter first; revisit if discoverability feels lacking).

## Assumptions to Validate

- Hiding archived link rows in Markdown read view (while leaving the link intact in edit mode) feels intuitive rather than surprising when switching between read and edit.
- Ancestor `archived: true` always wins over descendants (no per-child `archived: false` un-hide exception needed).
- A folder without an index note (`README.md`) can be archived either by creating its minimal `README.md` with `archived: true` or is out of scope for swipe-to-archive (since Markdown link lists always point to a note path).
- Accessing an archived note directly (via Search with archived included, direct link, or already-open tab) should display a clear "Archived" banner with a one-tap `Unarchive` action (and indicate when archive is inherited from an ancestor).
