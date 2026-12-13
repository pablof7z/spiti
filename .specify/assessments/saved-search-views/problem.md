# Problem Definition: Saved Search Views Replacing Fixed Navigation

- **Slug**: saved-search-views
- **Created**: 2026-12-13
- **Inputs used**: intake.md | research.md

## Problem Statement

Household members using Spiti+ currently navigate through overlapping fixed chrome on iPhone (both a 5-tab bottom bar and a slide-over sidebar) and hardcoded top-level destinations (`Todos`, `Calendar`, `Contacts`) across platforms, while Search only supports plain text and hashtags. Because views are hardcoded and searches cannot be filtered richly or saved, household members cannot create reusable slices of their workspace (such as one project's open tasks assigned to them) without re-applying filters manually every time, nor can the app drop redundant navigation chrome.

## Affected Users & Stakeholders

- **Users**: Non-technical household members on iPhone, iPad, and Mac — need effortless access to everyday notes, tasks, dates, and contacts without learning query syntax or fighting cluttered navigation chrome.
- **Users (Power / Household Organizers)**: The member who sets up projects and routines (e.g. Pablo) — needs reusable filtered views scoped to specific projects, people, tags, or dates without requesting hardcoded tabs.
- **Stakeholders**: Product owner (Pablo) and app maintainers — want one coherent navigation model across iPhone, iPad, and Mac rather than parallel tab-bar and sidebar navigation code.

## Goals

- Unify navigation across iPhone, iPad, and Mac around one sidebar/drawer model instead of separate bottom-tab and sidebar destinations.
- Treat specialized destinations (`Todos`, `Calendar`, `Contacts`) and custom slices as the same concept: filtered views of household Markdown notes.
- Give household members a search experience that stays simple for casual queries (such as `#marina`) while progressively revealing richer filtering, sorting, and saving when needed.
- Let members pin frequently used filtered views to the sidebar with at-a-glance status (such as item counts or unread changes).

## Non-Goals

- Turning Spiti+ into a developer query-language tool (raw text boolean syntax as the primary UX).
- Replacing Markdown files or frontmatter as the readable, editable source of truth (Constitution Principle III).
- Redesigning the note editor, live collaboration, onboarding, or settings flows.
- Requiring household members to configure views before they can see their existing todos, calendar, or contacts.

## Success Metrics

- Casual lookup time: a non-technical user can search for a tag (e.g. `#marina`) in 2 or fewer interactions with no boolean operators visible on screen (baseline: 2 taps in current Search).
- Navigation simplification: compact iPhone eliminates the separate 5-tab bottom bar while keeping Search and default household views reachable in 1–2 interactions (baseline: 5 bottom tabs + slide-over drawer).
- Reuse of custom slices: a user can define a multi-facet filter (type + status + assignee + path + tags), save it, and reopen it from the sidebar `Views` section in 1–2 taps (baseline: impossible today; filters must be re-entered each session).
- Qualitative: household members can tell at a glance from the sidebar which saved views have open items or unseen collaborator updates (baseline: unseen dots exist only on notes and Contacts; counts exist only on iPhone bottom tab badges).

## Cost of Inaction

Spiti+ continues maintaining two overlapping navigation models on iPhone (5-tab bar plus slide-over drawer) and separate filter paths between `SearchView` and `Todos`/`Calendar`. Any new household workflow (such as project-scoped todos or person-scoped schedules) requires manual re-filtering on every visit or another hardcoded tab.

## Open Questions

- [NEEDS CLARIFICATION: Should saved Views be synced household-wide (shared across members), personal per-user/per-device, or support both?]
- [NEEDS CLARIFICATION: Without a bottom tab bar on iPhone, where should Search and Agent live so they stay quick to reach?]
- [NEEDS CLARIFICATION: Should default starter views (`Todos`, `Calendar`, `Contacts`) be pre-created automatically so existing workflows continue seamlessly?]
- [NEEDS CLARIFICATION: Does household usage actually need cross-field `OR` / nested boolean groups and `created_at` filtering, or do multi-value facet filters (`Assigned: Me or Unassigned`, include/exclude tags, `updated_at`/`due` presets) cover real needs?]
