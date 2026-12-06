# Concept: Markdown Outliner & Workflowy-Style Child Expansion

- **Slug**: markdown-outliner-navigation
- **Created**: 2026-12-06
- **Recommended option**: Option A — Seamless Markdown Outliner with Explicit Linked-File Expansion

## Options

### Option A — Seamless Markdown Outliner with Explicit Linked-File Expansion
- **Sketch**: Remove the native list-cell chrome, separators, and swipe actions so notes read and edit like clean, continuous Markdown prose and lists across iPhone and Mac. Plain indented bullets stay ordinary nested Markdown inside the current file. Any bullet can be explicitly promoted into a linked child `.md` file (via an inline/context or keyboard action) or zoomed into by tapping its link/bullet. Once a bullet links to a child `.md` file, a subtle inline disclosure toggle expands or collapses that child file's outline directly beneath the bullet—recursively across multiple levels—so the user can view and edit child and grandchild `.md` files right inside the parent note without navigating back and forth. Expanded child paths are persisted **per-device** locally (keeping shared `.md` frontmatter clean in Obsidian and avoiding cross-member view churn) so deep views reopen as left on that device. List items support drag-and-drop reordering (moving an item and its nested subtree together), and unlinked sibling `.md` files in a directory are automatically added as Markdown bullet links to that directory's `README.md` (with multi-peer deduplication) instead of a separate "Also in this folder" section.
- **Appetite**: medium
- **Trade-offs**:
  - *Wins*: Delivers the Workflowy deep-tree viewing and inline multi-file editing experience while keeping plain Markdown lists clean (no file explosion in Obsidian/`~/Sync/household`); every edit maps deterministically to its owning `.md` file and Loro CRDT; clean subtree drag-and-drop on both touch and Mac pointer.
  - *Sacrifices*: Requires an explicit action to promote a bullet into its own child `.md` file rather than splitting every indented line into a file automatically; multi-file inline editing still requires careful handling of save states, cycles, and cross-file boundaries.
- **Rabbit holes**: Cross-file drag-and-drop (moving a subtree across two different `.md` files and rewriting relative links), circular transclusion loops (`A → B → A`), and duplicate bullet insertion when two offline peers both auto-append an unlinked file to `README.md`.

### Option B — Auto-Sharding Workflowy Tree (Indent-to-Split `.md` Files)
- **Sketch**: Uses the same seamless borderless Markdown outliner UI, frontmatter-persisted expansion, drag-and-drop reordering, and `README.md` auto-linking as Option A, but automatically promotes any bullet into a companion `.md` file the moment nested children are added under it (for example, indenting `* grandchild` under `* child` automatically splits `child` into its own `.md` file and leaves only the link in the parent). Building a deeply nested multi-file tree requires zero manual "create linked note" step—just indent and type.
- **Appetite**: large
- **Trade-offs**:
  - *Wins*: Purest Workflowy ergonomics for rapidly spinning up multi-file trees without stopping to promote items manually.
  - *Sacrifices*: Turns ordinary indented checklists and quick outlines into dozens of tiny `.md` files in `~/Sync/household` and Obsidian; creates jarring surprises when someone writes normal nested bullets in Obsidian; adds complex file lifecycle questions when outdenting, renaming, or emptying a parent bullet.
- **Rabbit holes**: File deletion vs. retention when removing the last child; renaming files vs. keeping stale slugs when editing a bullet's title; filename collisions on common headings like "Notes" or "Tasks"; infinite churn between Obsidian's normal nested bullets and the app's auto-sharding.

### Option C — Restored Plain Markdown Text Canvas + Collapsible Linked Previews
- **Sketch**: Return directly to the existing Spec 005 live-rendered Markdown text editor (true single-canvas text selection, copy/paste, formatting, and interactive checkboxes) and replace "Also in this folder" with `README.md` auto-appended links. Add a keyboard/context action to create or open a linked note, line-based drag-and-drop list reordering, and collapsible inline previews for linked `.md` files (with expanded state stored in frontmatter and quick-add or one-tap zoom into the child file) instead of full live multi-file tree editing inside the parent canvas.
- **Appetite**: small
- **Trade-offs**:
  - *Wins*: Smallest and fastest shift away from the native list/swipe UI; reuses existing working Spec 005 Markdown text presentation; completely avoids multi-file CRDT cursor/undo complexity; native cross-paragraph text selection works out of the box.
  - *Sacrifices*: Does not provide true Workflowy-style inline editing across 3+ nested `.md` files in one unified tree (deep edits still require quick-add or zooming into the child note); drag-and-drop list reordering inside a single text view is noticeably less fluid than native node-level DnD.
- **Rabbit holes**: Injecting interactive collapsible regions and drag handles into a single text view without breaking TextKit cursor positioning, Dynamic Type, or VoiceOver traversal.

## Recommendation

Recommend **Option A — Seamless Markdown Outliner with Explicit Linked-File Expansion**. It directly solves every stated goal—eliminating the native list/swipe UI, restoring a clean Markdown feel, delivering true Workflowy-style multi-level inline viewing and editing across child `.md` files, keeping drag-and-drop list reordering reliable on iPhone and Mac, and unifying folder discovery into `README.md`—without the Obsidian file-explosion and external-editor conflicts of Option B, and without giving up true inline multi-file editing as Option C does.

## Out of Scope (for the recommended option)

- Automatic file splitting on every plain bullet indent (plain nested bullets stay plain Markdown unless explicitly promoted, or unless Pablo explicitly chooses Option B).
- Cross-file drag-and-drop that rewrites relative links across separate `.md` files in the first slice (keep DnD within the same file's list first, moving a bullet + its inline children together).
- Changes to peer-to-peer Loro/Iroh sync transport, invites, roster, or `.household.json`.
- Auto-renaming or deleting `.md` files on disk when a parent bullet's display text is edited or removed.

## Validated Decisions (2026-12-06)

- **Direction**: Confirmed **Option A** — plain nested bullets stay in the current `.md` file until explicitly promoted to a linked child `.md` file; linked bullets support recursive inline expansion and editing.
- **Expansion state**: Confirmed **per-device local persistence** (no shared frontmatter `expanded` key, preserving clean Obsidian files and independent views per household member).
- **`README.md` auto-linking**: Confirmed **yes** — replace *Also in this folder* by auto-appending unlinked directory files as Markdown bullet links in `README.md`, with multi-peer deduplication, accepting that deleting a bullet without deleting/moving the file will re-add it.
