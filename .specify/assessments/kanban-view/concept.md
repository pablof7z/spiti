# Concept: Fizzy-Style Kanban View

- **Slug**: kanban-view
- **Created**: 2026-12-14
- **Recommended option**: Option A — Fizzy-Style Board Layout in Saved Views (Frontmatter-Backed)

## Options

### Option A — Fizzy-Style Board Layout in Saved Views (Frontmatter-Backed)
- **Sketch**: Add **Kanban** as a layout option for Notes Saved Views (alongside `List` and `Cards`), where each matching note renders as a lightweight card grouped by a YAML frontmatter property (defaulting to `status`, configurable per view). Adopt Fizzy's signature calm mechanics: boards come with **Not Now**, **Maybe?** (default landing column for notes without a status), optional user-defined color-coded active columns, and **Done**. On Mac and iPad, peripheral or inactive columns fold into slim vertical strips (rotated title + card count badge) that expand on tap so active work stays front-and-center; on iPhone, columns collapse into an uncluttered vertical accordion / single-expanded-column view with one-tap "Move to…" actions instead of fragile cross-column dragging. Moving a card writes the updated property cleanly to the note's YAML frontmatter (respecting note locks) and syncs like any normal edit.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**: Delivers the distinctive Fizzy feel (calm focus, folded columns, triage defaults, color-coded stages) while plugging cleanly into Spiti+'s existing Saved Views, card rendering, and plain-Markdown frontmatter. Sacrifices inline checklist-item cards (one note = one card) and omits Fizzy's automated background card closing.
- **Rabbit holes**: Custom drag-and-drop polish across Mac Catalyst vs. iPad vs. iPhone; manual card ordering within a column (if added, requires extra metadata — better to rely on the view's existing Sort order in v1); Accessibility / Dynamic Type layout for rotated vertical column strips.

### Option B — Lightweight Grouped-Cards Board (Minimal Generic Kanban)
- **Sketch**: Add a straightforward **Kanban** layout to Notes Saved Views that groups cards into standard side-by-side columns by any chosen frontmatter property or `#tag`, with horizontal scrolling on Mac/iPad, a column picker on iPhone, and drag-or-menu moves. Skips Fizzy's folded-column strips, opinionated `Not Now` / `Maybe?` / `Done` defaults, and stage color coding.
- **Appetite**: small (days)
- **Trade-offs**: Smallest implementation footprint and fully generic for any property/tag grouping, but feels like a generic Trello clone rather than Fizzy — losing the visual calm and triage ergonomics that motivated the request.
- **Rabbit holes**: Tag-backed columns are ambiguous when a note carries multiple column tags at once (moving a card must know which old tag to remove vs. preserve).

### Option C — Dedicated First-Class Fizzy Board Presentation
- **Sketch**: Introduce `Kanban` as a new top-level Saved View presentation (alongside `Notes`, `Todos`, `Calendar`, `Contacts`) with the full Fizzy workflow: folded peripheral columns, custom colored stages, inline "+ Add card" directly inside any column (creating a new note with that stage pre-filled), visual completion/creator stamps, and a manual "Stale cards" review bar that bubbles up untouched cards for one-tap postponing to `Not Now` (avoiding silent background writes).
- **Appetite**: large (2–4 weeks)
- **Trade-offs**: Closest end-to-end Fizzy experience, especially for teams/households creating and triaging cards directly on the board. Carries the highest UI, settings-schema, and cross-device maintenance cost, and introduces a fifth top-level presentation type when `Notes` already supports `List` and `Cards`.
- **Rabbit holes**: Deciding where newly created inline cards live in the folder tree (when a Saved View has no single path filter); staleness thresholds and sync noise if two members triage stale cards concurrently; keeping `.settings.json` schema lean.

## Recommendation

**Option A — Fizzy-Style Board Layout in Saved Views (Frontmatter-Backed)** is the recommended path.

It directly satisfies the user's goal — a calm, Fizzy-inspired Kanban view available right inside Spiti+'s newly unified Saved Views — without over-building a separate presentation type or introducing risky background mutations. Frontmatter-backed columns (`status:` by default, overridable per view) keep every note 100% plain-Markdown and cleanly synced, while reusing `SavedView` filtering, sorting, and card rendering. Inline "+ Add card" (from Option C) can be layered in cleanly later if boards become a primary capture surface.

## Out of Scope (for the recommended option)

- Inline checklist/todo items as standalone Kanban cards (cards represent Markdown notes in v1).
- Automatic background auto-close or auto-postpone of stale notes.
- Manual drag-to-reorder *within* a single column (cards follow the Saved View's Sort setting).
- Swimlanes, WIP limits, story points, or agile metrics.

## Assumptions to Validate

- Pablo confirms 37signals' **Fizzy** is the reference app he had in mind (and that folded columns + `Not Now` / `Maybe?` / custom / `Done` triage are the key traits he wants).
- Notes (one Markdown file per card) with a YAML frontmatter property (`status:` by default) match how he wants to use Kanban views, rather than individual inline `- [ ]` checkboxes.
- Relying on the Saved View's existing Sort order within each column (instead of custom manual card ranking) is acceptable for v1.
