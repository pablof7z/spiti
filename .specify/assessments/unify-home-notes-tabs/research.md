# Idea Research: Unify Home and Notes Tabs with Inline Recent & Pinned Widget

- **Slug**: unify-home-notes-tabs
- **Created**: 2026-12-07
- **Evidence confidence (overall)**: high (codebase architecture, existing specs, and UX/HIG analysis are directly observed; household user preference on widget semantics and Todos placement remains an explicit owner decision)

## Users & Demand

- **Direct product-owner signal**: Pablo proposed unifying the Home and Notes tabs and replacing the dedicated Home feed with an inlinable widget for recently modified and pinned entries — [source: `.specify/assessments/unify-home-notes-tabs/intake.md`] (confidence: high, cited).
- **Observed cross-tab disorientation in current iOS navigation**: Tapping any Pinned, Due This Week, or Recently Modified item on `HomeTabView` calls `onOpenEntry(entry.path)`, which switches `selectedTab = .notes` and overwrites `notesNavPath` (`WorkspaceViews.swift:160-249`). Pressing Back from that note returns to the Notes root (`README.md`), not back to Home. By contrast, tapping `Todos` pushes inside `HomeTabView`'s own `NavigationStack` (`HomeView.swift:168-178`). Under UX Heuristics (Krug's Trunk Test; Nielsen #4 Consistency and Standards), this splits the user's mental model and breaks Back expectations — [source: `apps/ios/Spiti/HomeView.swift`, `apps/ios/Spiti/WorkspaceViews.swift`] (confidence: high, cited).
- **Redundant root destinations across both iPhone and iPad/Mac**:
  - On iPhone, `Home` and `Notes` both act as entry points into workspace notes, and both display recent notes (`/README.md` renders sibling root files sorted by recency in `DirectoryCardsFooterView`, while `Home` renders Recently Modified across all depths) — [source: `apps/ios/Spiti/HomeView.swift`, `apps/ios/Spiti/BlockNoteEditor.swift`, `apps/ios/Spiti/WorkspaceIndex.swift:211-270`] (confidence: high, cited).
  - On iPad/Mac Catalyst (`WorkspaceSplitView.swift` & `WorkspaceSidebarOutlineView.swift`), the sidebar top section shows `Home`, `Notes` (`/README.md`), and `Contacts`, immediately followed by a `"Notes"` section header with the full workspace tree — creating two visually adjacent "start here for notes" entries (`Home` and `Notes`) above the tree — [source: `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift:166-240,360-369`] (confidence: high, cited).
- **Unverified household preference on Daily Usage**: No telemetry exists for how often household members open `Home` vs. `Notes` vs. `Due This Week` vs. `Todos` — [ASSUMPTION] (confidence: low).

## Prior Art

- **Spec 010 (`010-home-feed-crm-and-photos`)**: Introduced the 3-tab bottom bar (`Home`, `Notes`, `Contacts`) on 2026-12-07 to give **Search** and **Settings** a top-level home, surface frontmatter `due:` items within 7 days, show Recently Modified entries, and open `/README.md` in `Notes` with recency-sorted `DirectoryCardsFooterView` cards below it — [source: `specs/010-home-feed-crm-and-photos/spec.md`, `.specify/assessments/home-feed-crm-and-photos/decision.md`] (confidence: high, cited).
- **Pinning already exists in frontmatter & UI (commit `1168025`)**: `NoteDocument.isPinned` / `settingPinned(_:)` already stores `pinned: true` in YAML frontmatter (synced via plain Markdown across peers), `WorkspaceDocumentScreen`'s `[...]` menu already provides **Pin / Unpin**, and `WorkspaceIndex.pinnedItems` already computes the sorted pinned list — [source: `apps/ios/Spiti/NoteDocument.swift:160-181`, `apps/ios/Spiti/WorkspaceViews.swift:633-641`, `apps/ios/Spiti/WorkspaceIndex.swift:204-209`] (confidence: high, cited).
- **CRM exclusion from Recently Modified (commit `41b20af`)**: Recently Modified on Home explicitly excludes `/crm/` contacts (`excludingPinned: true, excludingCRM: true`), keeping contacts scoped to the Contacts tab while still allowing pinned contacts or due-dated contacts to surface — [source: `apps/ios/Spiti/HomeView.swift:27-29`, `apps/ios/Spiti/WorkspaceIndex.swift:211-230`] (confidence: high, cited).
- **Spec 013 (`013-todos-view`, commit `576c0c1`)**: Just placed **Todos** under a `Views` section on `HomeTabView` (`Home → Views → Todos`) specifically to avoid adding a 4th bottom tab or sidebar root item when `Home`, `Notes`, and `Contacts` already occupied 3 slots — [source: `specs/013-todos-view/spec.md:80,113`, `apps/ios/Spiti/HomeView.swift:59-108`, `apps/ios/DESIGN.md:10`] (confidence: high, cited).
- **Spec 014 (`014-page-outline-mode`, in planning)**: Adds **Outline Mode** to `WorkspaceDocumentScreen`'s `[...]` Note Actions menu and hides `DirectoryCardsFooterView` while in Outline Mode. Does not depend on a separate Home tab — [source: `specs/014-page-outline-mode/spec.md:129-132`] (confidence: high, cited).
- **External precedent (Obsidian / Notion / Craft / Apple Notes)**:
  - **Apple Notes** has no separate Home tab; it uses a single hierarchy/list with a collapsible **Pinned** section at the top and recency ordering below — [source: Apple HIG / iOS system app conventions referenced in `apps/ios/DESIGN.md:19`] (confidence: high, cited).
  - **Obsidian** uses plain-Markdown "Home / Dashboard" notes (often via Dataview/Bases or fenced query blocks embedded directly in a root note) or pinned tabs/bookmarks, letting users place dynamic lists inside any Markdown page — [ASSUMPTION based on well-known product behavior] (confidence: medium).
  - **Notion / Craft** let users keep a root workspace page while surfacing Recent/Favorites either in the sidebar or as collapsible blocks — [ASSUMPTION based on well-known product behavior] (confidence: medium).

## Market & Context

- **Current workaround / cost of doing nothing**: Users maintain two overlapping mental destinations (`Home` for recent/pinned/due/todos + Search/Settings; `Notes` for `/README.md` and browsing/creating notes). On iPhone, opening a note from Home jumps tabs and loses Back-to-Home context; reaching Search or Settings from Notes or Contacts requires switching back to Home first — [source: `apps/ios/Spiti/HomeView.swift:207-225`, `apps/ios/Spiti/WorkspaceViews.swift:159-249`] (confidence: high, cited).
- **Tab budget opens up**: Merging `Home` and `Notes` frees a top-level slot on both iPhone's `TabView` (dropping from 3 to 2 tabs, or staying at 3 tabs if `Todos` is promoted to a first-class tab) and on iPad/Mac's sidebar top section — [source: `apps/ios/Spiti/WorkspaceViews.swift:10-14`, `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift:364-366`] (confidence: high, cited).

## Data & Constraints

- **Markdown as single source of truth (Constitution Principle III)**: "For workflows that use Markdown as their source of truth, the files MUST remain readable and editable by household members." Any Markdown-embedded widget syntax must degrade cleanly as readable plain text in Obsidian, Git, and other editors without corrupting notes — [source: `.specify/memory/constitution.md:30-35`] (confidence: high, cited).
- **Single-`UITextView` editor architecture (`BlockNoteEditor.swift`)**:
  - `BlockNoteEditor` uses a TextKit 1 `UITextView` (`MarkdownTextView`) with `MarkdownPresentation`, `MarkdownGutter`, `CollaboratorMarkerOverlay`, and a SwiftUI `DirectoryCardsFooterView` hosted via `UIHostingController` positioned below the text inside the `UITextView`'s scroll surface (`BlockNoteEditor.swift:296-365`) — [source: `apps/ios/Spiti/BlockNoteEditor.swift`] (confidence: high, cited).
  - Rendering an interactive SwiftUI view *above or below* the `UITextView` text (or via a SwiftUI container/footer) is already proven by `DirectoryCardsFooterView` and `ContactHeaderCard` (`.safeAreaInset(edge: .top)`).
  - Rendering an interactive multi-row widget *mid-document* inside TextKit 1 `UITextView` (around a fenced block or token) is substantially more complex: it must coordinate `NSTextAttachment` or exclusion paths / overlaid `UIHostingController` frames with text reflow, caret movement, selection, copy/paste, live remote collaborator cursors (`CollaboratorMarkerOverlay`), Dynamic Type (Accessibility-XXXL), and VoiceOver reading order — [source: `apps/ios/Spiti/BlockNoteEditor.swift:50-175,296-365`] (confidence: high, cited).
- **Compact iPhone toolbar crowding (375pt iPhone SE, iOS 17+)**:
  - Currently `HomeTabView` holds `Search` and `Settings` in `.topBarTrailing`.
  - `WorkspaceDocumentScreen` (`/README.md`) ALREADY holds optional `Collaborators`, `[...]` Note Actions, and `[+]` New Note in `.topBarTrailing` (`WorkspaceViews.swift:629-666`).
  - Merging without re-homing `Settings` (e.g., to `.topBarLeading` on root, where no Back button exists) would pack 4–5 buttons into `.topBarTrailing`, violating Apple HIG touch-target and clarity standards on 375pt widths — [source: `apps/ios/Spiti/WorkspaceViews.swift:615-667`, `.agents/skills/ios-hig-design/SKILL.md:26-45`] (confidence: high, cited).
- **Synced timestamps & pinning already work offline and across peers**: `NotesPeer` already syncs `updated_at_ms` per note and YAML frontmatter `pinned: true` and `due: YYYY-MM-DD`, so zero Rust/backend changes are needed — [source: `specs/010-home-feed-crm-and-photos/spec.md:51-54`, `apps/ios/Spiti/NoteDocument.swift:160-189`] (confidence: high, cited).
- **Keyboard shortcuts (`SpitiCommands.swift`)**: Currently maps `⌘1` Home, `⌘2` Notes, `⌘3` Contacts, `⌘F` / `⌘K` Search, `⌘,` Settings — these must be updated coherently when tabs/sidebar items change — [source: `apps/ios/Spiti/SpitiCommands.swift:60-77`] (confidence: high, cited).

## Evidence Against the Idea

- **Existing Home content exceeds just Pinned + Recently Modified**: `HomeTabView` currently also owns (1) **Views → Todos** (just shipped in Spec 013), (2) **Due This Week** (`due:` frontmatter rollup), (3) **Search & Settings** toolbar buttons on iPhone, and (4) the **sync/folder unavailable banner**. Removing Home without an explicit, clean home for each of these would regress recently shipped features — [source: `apps/ios/Spiti/HomeView.swift:45-165`, `specs/013-todos-view/spec.md:80`] (confidence: high, cited).
- **Visual clutter / duplication risk on `/README.md`**: `/README.md` is both an editable Markdown document AND already renders `DirectoryCardsFooterView` (root sibling files sorted by recency). Adding a Pinned + Recently Modified widget to `/README.md` could crowd the writing surface or duplicate top-level files already shown as directory cards if their roles aren't clearly separated — [source: `apps/ios/Spiti/BlockNoteEditor.swift:821-914`, `apps/ios/Spiti/WorkspaceIndex.swift:242-270`] (confidence: high, cited).
- **Markdown-embedded widget complexity vs. simplicity**: If "inlinable widget" means a custom Markdown block embeddable at arbitrary line positions inside any `.md` file, it introduces non-standard Markdown syntax (tension with Constitution Principle III if unreadable in Obsidian) and significant TextKit 1 layout/cursor/accessibility engineering risk compared to a native collapsible section or footer — [source: `.specify/memory/constitution.md:30-35`, `apps/ios/Spiti/BlockNoteEditor.swift`] (confidence: high, cited).
- **Churn immediately after Spec 010 & Spec 013**: Home and its `Views → Todos` section were just built and verified; unifying requires updating `WorkspaceRootView`, `WorkspaceSplitView`, `WorkspaceSidebarOutlineView`, `SpitiCommands`, `DESIGN.md`, and UI review tests — [source: `git log` commits `3e2278f`, `9ca603f`, `576c0c1`] (confidence: high, cited).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Does "inlinable widget" mean (a) a Markdown directive/block you can embed inside `README.md` (or any note) to control where Pinned & Recently Modified appear, or (b) a native collapsible/inline section built into the unified root screen (without custom Markdown syntax)?]
- [NEEDS CLARIFICATION: Where should `Todos` (from Spec 013) live once the Home tab is merged — promoted to its own top-level tab/sidebar item (`Notes` / `Todos` / `Contacts`), or kept as a compact entry/widget inside the unified root screen (2 tabs: `Notes` + `Contacts`)?]
- [NEEDS CLARIFICATION: What should happen to `Due This Week` — keep it folded into the widget/Todos, or drop it from the root screen?]
- [NEEDS CLARIFICATION: On `/README.md`, how should the Pinned/Recent widget coexist with existing `DirectoryCardsFooterView` (keep both with clear separation, make the widget collapsible/tabbed, or let the widget replace root directory cards)?]
- [NEEDS CLARIFICATION: What should the unified tab and root sidebar item be named (`Home` or `Notes`)?]

## Sources

- Repository files (local read-only inspection):
  - `apps/ios/Spiti/HomeView.swift`
  - `apps/ios/Spiti/WorkspaceViews.swift`
  - `apps/ios/Spiti/WorkspaceSplitView.swift`
  - `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`
  - `apps/ios/Spiti/BlockNoteEditor.swift`
  - `apps/ios/Spiti/WorkspaceIndex.swift`
  - `apps/ios/Spiti/NoteDocument.swift`
  - `apps/ios/Spiti/ContactsView.swift`
  - `apps/ios/Spiti/SpitiCommands.swift`
  - `apps/ios/DESIGN.md`
  - `.specify/memory/constitution.md`
  - `specs/010-home-feed-crm-and-photos/spec.md`
  - `specs/013-todos-view/spec.md`
  - `specs/014-page-outline-mode/spec.md`
  - `.specify/assessments/home-feed-crm-and-photos/decision.md`
  - `.agents/skills/ux-heuristics/SKILL.md`
  - `.agents/skills/ios-hig-design/SKILL.md`
