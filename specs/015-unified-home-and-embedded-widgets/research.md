# Technical Research: Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links

**Feature**: `015-unified-home-and-embedded-widgets`  
**Date**: 2026-12-07

## Decisions

### 1. Inline Widget Rendering Architecture inside `BlockNoteEditor`
- **Decision**: Render recognized fenced Markdown widget blocks (`pinned`, `recent`, `due`) inline inside `BlockNoteEditor`'s existing single TextKit 1 `UITextView` using the exact same non-mutating anchor-character + glyph-suppression + `paragraphSpacing` reservation mechanism already proven by inline images (`MarkdownPresentation.imageSpans`), backed by `UIHostingController<EmbeddedWidgetCardView>` subviews placed directly inside `textView` (just like `DirectoryCardsFooterView`).
- **Rationale**:
  - Preserves 100% unmodified UTF-16 text storage so Loro sync, live remote collaborator cursors (`CollaboratorMarkerOverlay`), undo/redo, copy/paste, and `NoteDocument` frontmatter offsets never drift.
  - Because each `UIHostingController` is a subview of `textView` (a `UIScrollView`), widgets scroll natively at 60fps with zero lag, accept SwiftUI taps and VoiceOver traversal cleanly, and compute exact dynamic heights via `sizeThatFits(in:)` for any Dynamic Type size (including Accessibility-XXXL) and iPad/Mac responsive width.
  - Switching a widget to raw Markdown editing simply removes its range from glyph suppression, restores normal monospace paragraph styling, and hides its hosted card while the user's cursor is inside the fence (or when explicitly toggled via the card's Edit button).
- **Alternatives considered**:
  - *Split SwiftUI `ScrollView` interleaving multiple `UITextView`s between widgets*: Breaks cross-block text selection, keyboard navigation across the whole note, and live remote cursor UTF-16 offset mapping.
  - *`NSTextAttachmentViewProvider` (TextKit 2)*: `BlockNoteEditor` intentionally uses TextKit 1 (`MarkdownTextView(usingTextLayoutManager: false)`) for deterministic `NSLayoutManagerDelegate` glyph suppression and live cursor rects. Mixing TextKit 2 would destabilize existing editing and Spec 014.

### 2. Widget Fenced-Block Grammar & Defaults
- **Decision**: Recognize triple-backtick or triple-tilde fenced blocks whose info string (case-insensitive, trimmed) is `pinned`, `recent`, or `due`:
  ````markdown
  ```pinned
  limit: 10
  ```

  ```recent
  limit: 10
  path: ^/projects/project1
  excludePinned: true
  includeContacts: false
  ```
  ````
  - Empty body is valid and uses defaults (`pinned`: unlimited, includes pinned contacts; `recent`: `limit: 10`, excludes hosting page, excludes `/crm/` contacts, excludes pinned when a `pinned` widget also exists on the same page; `due`: `days: 7`, `limit: 10`, includes overdue).
  - Unclosed fences stay literal text while typing; unknown keys or invalid regexes never crash (invalid `path` regex safely falls back to case-insensitive prefix matching).
  - Inside `isOutlineMode`, widget blocks stay literal fenced code blocks and are never rendered as interactive cards or split into descendant files.
- **Rationale**: Matches Obsidian/Opensidian fenced widget conventions, remains 100% readable in plain-text editors (Constitution Principle III), and keeps parsing O(N) in pure Swift.
- **Alternatives considered**:
  - *HTML comments or proprietary tags (`<!-- spiti:recent -->`)*: Ugly when editing, awkward to configure with multi-line options, and non-idiomatic compared to Obsidian fenced blocks.

### 3. Special `[[todo:...]]` Link Grammar & Frontmatter Filtering
- **Decision**: Parse inline links matching `\[\[todo:([^\]|\r\n]*)(?:\|([^\]\r\n]+))?\]\]` (outside fenced code blocks and inline code spans) via a dedicated pure-Swift `TodoLinkParser`:
  - Empty query (`[[todo:|Open TODO view]]` or `[[todo:]]`) opens unfiltered `TodosView`.
  - Comma- or ampersand-separated `key=value` pairs support:
    - Reserved keys: `path` (normalized workspace path regex with safe prefix fallback; e.g. `^/projects/project1` matches `projects/project1.md` and `projects/project1/...`), `tag` (strips optional `#`), `due` (`overdue`, `week`/`dueThisWeek`, `any`/`hasDueDate`), `person` (`me`/`mine`, `unassigned`, or case-insensitive member name), `scope` (`notes`, `contacts`, `all`), `q` (search query), `sort` (`recent`, `oldest`, `due`, `name`, `count`).
    - Any other `key=value` pair (e.g., `status=blocked`) creates a `TodoPropertyFilter(key:value:)` matched case-insensitively against each source page's YAML frontmatter properties (`NoteDocument.customProperties` + built-in fields).
  - In `MarkdownPresentation`, `[[todo:...|Label]]` suppresses `[[todo:<query>|` and `]]` (showing only `Label` styled as a tappable link with custom URL scheme `spiti-todo-link://open?...`, and rendering a subtle checklist symbol cue via the anchor bracket). Bare `[[todo:]]` (no label) anchors `"Todos"` cleanly and routes identically. Moving the caret inside the span reveals raw editable text.
- **Rationale**: Directly implements Pablo's canonical examples (`[[todo:|Open TODO view]]` and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`), extends `TodoFilterState` cleanly without breaking existing Spec 013 filters, and exposes active link-provided filters as removable pills in `TodosView`.
- **Alternatives considered**:
  - *Standard Markdown link `[Label](todo:...)` only*: Does not match Pablo's explicit `[[todo:...|Label]]` wikilink syntax. (We can keep standard note links `[Label](path.md)` untouched and support `[[todo:...]]` cleanly.)

### 4. Unified `Home` Navigation Chrome Across iPhone, iPad, and Mac Catalyst
- **Decision**:
  - Retire `HomeTabView` and `WorkspaceTab.notes`; reduce `WorkspaceTab` to `.home` (`house`, rooted at `/README.md`) and `.contacts` (`person.crop.circle`).
  - Reduce `WorkspaceSidebarSelection` top roots to `.home` (`/README.md`) and `.contacts` (removing `.notesRoot`, keeping `.note(path:)`, `.newDraft(directory:)`, and adding `.todos(TodoViewLaunch)` so opening a `[[todo:...]]` link on iPad/Mac pushes cleanly into the detail navigation stack or history!).
  - Compact iPhone `Home` root toolbar: `.topBarLeading` = **Settings** (`gearshape`, `⌘,`), `.topBarTrailing` = optional **Collaborators**, **Search** (`magnifyingglass`, `⌘F`), **Note Actions** (`...`), and **New Note** (`+`, `⌘N`). On iPad/Mac, **Search** and **Settings** stay in the sidebar toolbar (`showsRootUtilities: false` on detail `WorkspaceDocumentScreen`).
  - Keyboard shortcuts (`SpitiCommands`): `⌘1` Home, `⌘2` Contacts (remove separate Notes command).
  - `WorkspaceDestination` gains `.todos(TodoViewLaunch)` so tapping any `[[todo:...]]` link from Home, any nested note, or even a contact note pushes `TodosView` directly on the current `NavigationStack` (and Back preserves filters on drill-down, then returns to the originating note!).
- **Rationale**: Eliminates cross-tab teleportation completely, keeps 375pt iPhone SE toolbars spacious and HIG-compliant, removes duplicate `Home` + `Notes` rows in the iPad/Mac sidebar, and keeps `Todos` accessible from every screen.

### 5. Non-Destructive Starter Home & Upgraded Workspaces
- **Decision**:
  - When a brand-new workspace creates its initial `/README.md` (empty workspace initialization in `WorkspaceStore`), seed clean readable Markdown containing `# Home`, `[[todo:|Open Todos]]`, a ```` ```pinned ```` block, and a ```` ```recent ```` block.
  - Never overwrite or mutate an existing workspace's `/README.md`.
  - Keep `DirectoryCardsFooterView` suppressed on `/README.md` only when `/README.md` contains an active `recent` widget block; keep it active on subfolders and on `/README.md` without a `recent` widget.
  - Add a compact **Todos** row (with live open count) at the top of `WorkspaceSearchSheet` when the search query is empty so upgraded workspaces without a `[[todo:...]]` link yet still have 1-tap access to Todos.
  - Add an **Insert** submenu inside `WorkspaceDocumentScreen`'s `[...]` Note Actions menu (`Pinned Widget`, `Recent Widget`, `Due Widget`, `Todos Link`) so users never have to memorize syntax.
- **Rationale**: Balances immediate out-of-the-box value for new workspaces with zero risk of touching user-authored notes on upgrade.
