# Concept: Unify Home and Notes Tabs with Markdown-Embedded Widgets & Special Todos Links

- **Slug**: unify-home-notes-tabs
- **Created**: 2026-12-07
- **Updated**: 2026-12-07 (owner decisions locked)
- **Recommended option**: Option B (Selected by owner) — Unified `Home` Tab + Markdown-Embedded Widget Blocks + Special `[[todo:...]]` Links

## Options

### Option A — Unified Root with Native Inline Recent/Pinned Widget & 3 Tabs (`Notes`/`Home`, `Todos`, `Contacts`)
- **Sketch**: Merge `Home` and `Notes` into a single root destination opening `/README.md`, promote **Todos** to a 3rd tab/sidebar item, and render a fixed native collapsible Pinned & Recently Modified section on the root screen without custom Markdown syntax.
- **Appetite**: small (2–4 days)
- **Trade-offs**: Fastest path with zero custom Markdown syntax, but widgets cannot be placed or customized inside notes and Todos occupies a permanent top-level tab.
- **Rabbit holes**: Overlapping top-level files between root directory cards and Recently Modified; toolbar crowding on compact screens.

### Option B — Unified `Home` Tab + Markdown-Embedded Widget Blocks + Special `[[todo:...]]` Links *(Selected)*
- **Sketch**: Unify `Home` and `Notes` into a single **Home** destination (`house` icon, opening `/README.md`), leaving a lean **2-tab** iPhone bar (**Home**, **Contacts**) and a 2-item top section on iPad/Mac (**Home**, **Contacts**) directly above the workspace tree. Surface dynamic lists via Obsidian/Opensidian-style fenced Markdown widget blocks (```` ```pinned ````, ```` ```recent ````, and optional ```` ```due ````) that render live inline in any note when reading and reveal editable plain-text fenced Markdown when focused/edited. Keep **Todos** reachable without a dedicated tab via special inline Markdown links — e.g. `[[todo:|Open TODO view]]` for unfiltered Todos and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` for pre-filtered Todos views embedded right inside `/README.md` or any project note. On iPhone's **Home** root, place **Settings** at top-left and **Search**, `[...]`, `[+]` at top-right.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**:
  - *Wins*: Eliminates redundant Home/Notes roots and cross-tab teleportation; delivers true Obsidian/Opensidian-style composability in plain Markdown (any page can embed recent/pinned widgets or pre-filtered Todos links); keeps top-level navigation maximally clean (2 tabs: Home + Contacts).
  - *Sacrifices*: Introduces Spiti-recognized fenced block and `[[todo:...]]` link conventions (still plain, readable Markdown in external editors) and requires careful inline rendering inside the single-surface editor so typing, selection, live collaborator cursors, Dynamic Type, and VoiceOver remain rock-solid.
- **Rabbit holes**: Inline block layout jitter when editing above a widget; cursor trapping or accidental partial deletion of widget fences; collaborator caret offset alignment around rendered widgets; handling arbitrary frontmatter filter keys (such as `status=blocked`) in `[[todo:...]]` links cleanly and transparently in the Todos filter bar.

### Option C — Lean 2-Tab App (`Home` + `Contacts`) Keeping Native Todos & Recent/Pinned in a Fixed Root Tray
- **Sketch**: Merge `Home` and `Notes` into **Home** for a 2-tab bar, keeping a hard-coded native tray on `/README.md` for Pinned, Recently Modified, and Todos.
- **Appetite**: small (2–3 days)
- **Trade-offs**: Keeps 2 tabs with small appetite, but lacks composability in Markdown and crowds `/README.md` with fixed chrome.
- **Rabbit holes**: Stacking fixed dashboard sections above or below `/README.md` on compact screens.

## Recommendation

**Option B** — selected by Pablo:
1. **Unified tab**: Named **Home** (`Home` + `Contacts` — 2 top-level tabs on iPhone, 2 top items on iPad/Mac sidebar above the workspace tree).
2. **Embedded widgets**: Obsidian/Opensidian-style fenced Markdown blocks (e.g., ```` ```pinned ````, ```` ```recent ````) usable inside `/README.md` or any note.
3. **Todos access**: Special inline Markdown links (`[[todo:|Open TODO view]]`, `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`) that push the existing **Todos** view pre-filtered by the link's query parameters.

## Out of Scope (for the selected option)

- iOS Home Screen (`WidgetKit`) widgets.
- General-purpose query/scripting language (e.g., full Dataview JS/SQL).
- Changes to `crates/notes-peer` sync protocol or binary storage (pinning, timestamps, frontmatter, and plain Markdown already sync).
- Redesigning `ContactsView`, `SettingsView`, or `Outline Mode` (Spec 014).

## Assumptions to Validate

- Fenced code blocks (```` ```pinned ````, ```` ```recent ````, optional ```` ```due ````) with simple optional `key: value` lines inside are readable in Obsidian/Opensidian and easy to edit.
- `[[todo:<filters>|<label>]]` supports both reserved filter keys (`path`, `tag`, `due`, `person`, `scope`, `q`, `sort`) and custom YAML frontmatter keys (like `status=blocked`), surfaced as removable active filter pills in the opened Todos view.
- Existing workspaces' `/README.md` files are never silently rewritten; new workspaces include starter `pinned`, `recent`, and `[[todo:|Todos]]` entries, and an easy Insert action lets existing users add widgets or Todos links without memorizing syntax.
