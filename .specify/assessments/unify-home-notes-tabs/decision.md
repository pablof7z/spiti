# Decision: Unify Home and Notes Tabs with Markdown-Embedded Widgets & Special Todos Links

- **Slug**: unify-home-notes-tabs
- **Decided**: 2026-12-07
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md, owner decisions (2026-12-07)

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct codebase evidence confirms redundant Home/Notes roots on iPhone and iPad/Mac plus broken Back expectations from Home-to-Notes cross-tab jumping. |
| Evidence strength | strong | Grounded in `HomeView`, `WorkspaceViews`, `WorkspaceSplitView`, `BlockNoteEditor`, `TodosModel`, `NoteDocument`, Specs 010/013/014, and confirmed owner decisions. |
| Value vs. inaction | strong | Simplifies top-level navigation to 2 destinations (`Home`, `Contacts`), eliminates tab teleportation, and unlocks composable Markdown widgets and contextual pre-filtered Todos links across any note. |
| Feasibility / appetite | adequate | Medium appetite (1–2 weeks): zero backend/Rust sync changes needed (`pinned`, `updated_at_ms`, and custom frontmatter already sync); main complexity is clean inline rendering of fenced widget blocks in the editor. |
| Strategic fit | strong | Deeply aligned with Constitution Principle III (plain, readable Markdown source of truth compatible with Obsidian/Opensidian) and native Apple HIG navigation. |
| Risk posture | adequate | Key risks (inline widget layout/cursor stability in TextKit 1, collaborator caret alignment, toolbar spacing on 375pt iPhone SE, and non-destructive discoverability for existing workspaces) are well-understood and explicitly bounded for specification and planning. |

## Owner Decisions Locked In

1. **Unified destination**: Merge `Home` and `Notes` into a single **Home** destination (`house` icon, rooted at `/README.md`), resulting in 2 tabs on iPhone (**Home**, **Contacts**) and 2 top sidebar items on iPad/Mac (**Home**, **Contacts**) above the workspace tree.
2. **Embedded widgets**: Use Obsidian/Opensidian-style fenced Markdown blocks (e.g., ```` ```pinned ````, ```` ```recent ````) rendered live inline when reading and editable as plain Markdown text when editing.
3. **Todos via special links**: Keep **Todos** out of the bottom tab bar and sidebar top section; open it via special inline Markdown links such as `[[todo:|Open TODO view]]` (unfiltered) and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` (pre-filtered by path/regex, frontmatter properties, tags, due status, person, or search).

## Verdict & Rationale

**Go** — proceed directly to `$speckit-specify`. All four previously blocking product questions are resolved by Pablo's decisions, all criteria score `adequate` or `strong`, and the design is cleanly scoped to iOS/Mac Catalyst with zero sync-protocol changes.

## If go — Handoff to `$speckit-specify`

- **Suggested feature directory**: `specs/015-unified-home-and-embedded-widgets`
- **Problem**: Unify Spiti+'s overlapping Home and Notes tabs into a single **Home** destination rooted at `/README.md`, replace the dedicated Home feed with Markdown-embeddable live widgets for pinned and recently modified entries, and make the Todos view reachable from any page via special unfiltered or pre-filtered `[[todo:...]]` links.
- **Chosen approach**: Option B — 2-tab (`Home`, `Contacts`) / 2-root-sidebar navigation; Obsidian/Opensidian-style fenced Markdown widget blocks (`pinned`, `recent`, optional `due`) rendered inline in notes; special `[[todo:<filters>|<label>]]` links pushing pre-filtered `TodosView` on the same navigation stack; Settings on iPhone Home leading toolbar and Search/Actions/New on trailing toolbar.
- **In scope / out of scope**:
  - *In scope*: Unified `Home` tab & sidebar navigation, compact iPhone toolbar re-homing (`Settings` leading, `Search`/`...`/`+` trailing), updated keyboard shortcuts (`⌘1` Home, `⌘2` Contacts), fenced Markdown embedded widgets (`pinned`, `recent`, optional `due`) with live rendering + source editing + optional configuration + insert helper, special `[[todo:...|Label]]` link parsing/rendering/navigation including path regex/prefix & frontmatter property filters (e.g., `status=blocked`), starter `/README.md` template for new workspaces, and deduplication with root directory cards.
  - *Out of scope*: iOS Home Screen (`WidgetKit`) widgets, full Dataview/SQL query language, Rust/`notes-peer` protocol changes, silent rewriting of existing users' `/README.md`, Contacts/Settings/Outline Mode redesigns.
- **Success metrics**: Zero cross-tab jumps from Home widgets/links; single `Home` starting point on iPhone/iPad/Mac; live widgets & `[[todo:...]]` links work 100% offline and round-trip cleanly as readable Markdown; zero `performAccessibilityAudit()` regressions across Light/Standard and Dark/Accessibility-XXXL on compact iPhone and clean Mac Catalyst build.
- **Carried-forward open questions**:
  - Exact starter `/README.md` layout for newly created workspaces and exact behavior when an existing workspace upgrades without any `[[todo:...]]` link in `/README.md` (discoverability via Insert action and/or Search quick jump).
