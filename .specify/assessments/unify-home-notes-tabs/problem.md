# Problem Definition: Unify Home and Notes Navigation

- **Slug**: unify-home-notes-tabs
- **Created**: 2026-12-07
- **Inputs used**: intake.md, research.md

## Problem Statement

Household members using Spiti+ must currently split their attention between two overlapping top-level destinations — **Home** (for recently modified notes, pinned items, upcoming due items, Todos, Search, and Settings) and **Notes** (for the root workspace page, creating/editing notes, and browsing the folder hierarchy). Opening a note from Home jumps into the Notes tab and breaks the user's Back expectation, while reaching Search or Settings from Notes requires leaving Notes first, adding unnecessary navigation friction across iPhone, iPad, and Mac.

## Affected Users & Stakeholders

- **Users**: Household members using Spiti+ on iPhone (tab bar) and iPad/Mac (sidebar) who switch frequently between resuming recent/pinned notes, editing the root workspace page, browsing nested notes, checking open todos, and searching across the workspace.
- **Stakeholders**: Pablo (product owner and primary decision-maker for Spiti+ navigation, Markdown conventions, and cross-platform UX).

## Goals

- Eliminate the split mental model and redundant root destinations between Home and Notes on iPhone, iPad, and Mac.
- Keep recently modified and pinned entries immediately reachable from the unified starting point without requiring a separate dedicated dashboard tab.
- Preserve predictable, same-stack navigation so opening a recent or pinned note and navigating back returns the user cleanly to where they came from.
- Preserve clear, low-friction access to everything currently reached through Home — especially Todos, global Search, Settings, and sync/folder status alerts — without crowding compact iPhone navigation bars.
- Maintain Spiti+'s core commitment to clean, human-readable Markdown files that work cleanly offline, across peer sync, and in external editors like Obsidian.

## Non-Goals

- Changing how notes are stored, synced, or pinned in the underlying sync layer (`notes-peer`) or altering YAML frontmatter schemas (`pinned`, `due`).
- Redesigning the Contacts (`/crm/`) experience, the Markdown text editor's core writing behavior, or the Todos view's internal filtering/sorting capabilities.
- Building iOS Home Screen (`WidgetKit`) widgets outside the app (unless explicitly requested later).
- Changing Settings, Onboarding, or invite flows.

## Success Metrics

- **Navigation unity**: Zero cross-tab jumps when opening a pinned or recently modified note from the app's primary starting screen; Back returns to the exact starting screen (baseline: 100% of Home → Note taps currently teleport to the Notes tab and break Back-to-Home).
- **Root destination simplicity**: Top-level navigation has a single starting destination for workspace notes on both iPhone tabs and iPad/Mac sidebar (baseline: 2 overlapping destinations — Home and Notes).
- **No feature regression**: All existing Home capabilities deemed retained (Pinned, Recently Modified, Todos, Search, Settings, sync/folder warning) remain reachable within 1 tap from the unified experience without toolbar crowding on compact 375pt screens (qualitative + simulator audit).
- **Accessibility & HIG bar**: Zero `performAccessibilityAudit()` regressions across Light/Standard and Dark/Accessibility-XXXL on compact iPhone, and clean Mac Catalyst navigation (baseline: passing on current `master`).

## Cost of Inaction

Leaving Home and Notes as separate tabs keeps two competing starting points for notes, preserves the jarring tab-teleport when tapping recent or pinned notes on iPhone, forces iPhone users back to Home just to open Search or Settings, and keeps `Home` and `Notes` stacked redundantly in the iPad/Mac sidebar.

## Open Questions

- [NEEDS CLARIFICATION: Should the "inlinable widget" be a Markdown-embeddable block that can be placed inside `/README.md` (or any note), or a native built-in inline section on the unified root screen?]
- [NEEDS CLARIFICATION: Once Home is merged with Notes, should `Todos` become its own top-level tab/sidebar destination (keeping 3 tabs) or remain inside the unified root screen (dropping to 2 tabs)?]
- [NEEDS CLARIFICATION: Should `Due This Week` remain visible on the unified root screen (e.g., inside the widget), be handled primarily by `Todos`, or be retired?]
- [NEEDS CLARIFICATION: How should Pinned & Recently Modified coexist with the existing recency-sorted directory cards shown below `/README.md` so files aren't visually duplicated?]
- [NEEDS CLARIFICATION: Should the unified tab and sidebar root be named **Home** or **Notes**?]
