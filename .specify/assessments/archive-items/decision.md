# Decision: Archive Items (Recursive Soft-Hide)

- **Slug**: archive-items
- **Decided**: 2026-12-15
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Directly requested by the primary user from a real workflow gap (`Projects` swipe only offers `Remove`) and backed by an existing manual `projects/archived/` workaround. |
| Evidence strength | strong | Grounded in direct user request, live screenshot, and verified source inspection of `NoteDocument`, `WorkspacePath.companionDirectory`, `WorkspaceIndex`, `SavedViewEvaluator`, `MarkdownReadView`, and `spiti search`. |
| Value vs. inaction | strong | Keeps active listings, search, todos, calendar, and project pages clean without deleting history or breaking Markdown links via manual folder moves. |
| Feasibility / appetite | strong | Option A fits a bounded `medium` appetite by building directly on existing boolean frontmatter (`pinned: true`), companion-directory ownership, and the shared Swift evaluator (`SavedViewEvaluator` / `spiti-search-engine`). |
| Strategic fit | strong | Directly aligns with Constitution Principle III (plain-Markdown source of truth) and Principle IV (reliable, reversible changes). |
| Risk posture | adequate | Cross-cutting surface area (ensuring no view leaks archived items) and read-vs-edit expectations on manual link lists are real but well-understood and straightforward to pin down in specification and tests. |

## Verdict & Rationale

**Go** with **Option A — Recursive Frontmatter Archive with Unified Default Filtering**. Every scorecard criterion is `strong` (with `adequate` risk posture and clear mitigations). The existing Spiti+ architecture already provides the exact primitives needed—boolean YAML frontmatter, companion-directory subtree ownership, and a unified query engine shared with `spiti search`—making recursive archiving high-leverage and cleanly bounded. A handful of product edge cases (link-list hiding vs. dimming, `spiti list` CLI parity, and ancestor-vs-child precedence) should be confirmed by Pablo before or at the start of `$speckit-specify`.

## If go — Handoff to `$speckit-specify`

- **Problem**: Household members have no non-destructive way to retire finished/inactive items and their nested sub-items from everyday listings, search, and filters without deleting them or breaking links.
- **Chosen approach**: Option A — Recursive `archived: true` YAML frontmatter (inheriting along `WorkspacePath.companionDirectory`), excluded by default across all Spiti+ listings, search, filters, todos, calendar, contacts, sidebar, Quick Open, autocomplete, read-view link lists, and `spiti search`, with an `Archive` swipe action on link rows (alongside `Remove`), note-level `Archive`/`Unarchive` actions, an archived banner when viewing an archived note directly, and an explicit archive filter (`Exclude` / `Include` / `Only`) in Search and Saved Views.
- **In scope / out of scope**:
  - *In scope*: `archived: true` frontmatter parsing/editing, recursive companion-directory inheritance, root `README.md` guard, default exclusion across all UI read/list/search/filter surfaces + `spiti search`, `Archive` trailing swipe action on Markdown link lists, explicit archive filter in Search/Saved Views, archived-note banner with one-tap `Unarchive` (or link to archived ancestor).
  - *Out of scope*: Auto-purge/trash timers, per-user private hiding, moving files on disk, archiving root `README.md`, Rust-side `spiti list` frontmatter filtering, and inline "Show archived" toggles inside every folder/link list.
- **Success metrics**: Archiving a parent removes parent + descendants from all default views without editing child files; unarchiving restores everything with zero broken links; archived items remain findable via explicit archive filter; archiving from a list row takes a single swipe-and-tap gesture.
- **Carried-forward open questions**: Resolved by Pablo on 2026-12-15 (KISS):
  - **Scope**: Option A — Unified App & Search Archive (`spiti list` stays raw; no extra inline "Show archived" browse chrome in v1).
  - **Hand-written links**: Leave as-is in Markdown source (never auto-remove bullet lines on archive); archived items show `(Archived)` on their title wherever displayed.
  - **Child override**: Simpler rule — ancestor `archived: true` always wins over descendants (no per-child `archived: false` override).
