# Problem Definition: Visual Stage-Based Triage for Household Views

- **Slug**: kanban-view
- **Created**: 2026-12-14
- **Inputs used**: intake.md, research.md

## Problem Statement

Household members managing multi-step projects and ongoing decisions in Spiti+ cannot see where items stand across workflow stages (such as parked, under consideration, active, and done) or move them between stages without opening each note individually to edit metadata. Existing list, card-grid, checklist, and calendar views show flat collections, hierarchies, or dates, leaving stage-based triage and active-work focus harder to scan — especially when a project accumulates dozens of items across different states.

## Affected Users & Stakeholders

- **Users**: Household organizers (primarily on Mac/iPad) — need a fast, low-clutter way to triage project items across stages, keep active work visually prominent, and park or finish items in one gesture.
- **Users**: Everyday household members (primarily on iPhone) — need to glance at what is active right now and move or complete an item on a small screen without fighting cramped horizontal scrolling or complex project-management chrome.
- **Stakeholders**: Pablo Fernandez (project owner) — sets product direction and UX quality bar for Spiti+.

## Goals

- Let household members view any matching slice of household work grouped by stage so active items stand out clearly from parked (`Not Now` / `Maybe?`) and completed (`Done`) items.
- Make changing an item's stage fast and direct from the view itself, without opening and manually editing each note.
- Keep the visual experience calm, lightweight, and uncluttered — inspired by 37signals' Fizzy (focusing attention on active stages while keeping peripheral stages tucked away until needed).
- Preserve Spiti+'s plain-Markdown source of truth so stage changes remain human-readable, editable in any text editor, and cleanly synced across household devices.

## Non-Goals

- Building a heavy agile/enterprise project manager (no sprints, story points, WIP limits, velocity charts, or swimlane matrices).
- Replacing existing Notes (list/cards), Todos, Calendar, or Contacts views.
- Automatic background note mutation (such as silently auto-closing or postponing stale household notes without explicit user action) in an initial release.
- Introducing proprietary, non-Markdown storage for item stage state.

## Success Metrics

- A household member can scan a project's items by stage and move an item from one stage to another in a single direct action (drag or quick menu) on both Mac/iPad and iPhone (baseline: currently requires opening the note, entering edit mode, and editing frontmatter/tags — 5+ steps).
- Peripheral stages (parked/completed) stay visually tucked away by default so active work remains scannable without excessive horizontal scrolling on Mac/iPad or vertical bloat on iPhone (qualitative UX check across Mac, iPad, and iPhone simulator reviews).
- Moving an item between stages leaves the underlying Markdown note clean, human-readable, and synced across household peers without conflicts or lost edits (baseline: N/A).

## Cost of Inaction

Household projects with multiple moving parts remain trapped in flat lists, ungrouped card grids, or ad-hoc tag filters. Members either keep mental track of which notes are parked vs. active vs. done, or fall back to external tools (or manual frontmatter edits) for lightweight stage tracking.

## Open Questions

- [NEEDS CLARIFICATION: Confirm 37signals' Fizzy is the exact reference app and which of its signature behaviors (folded peripheral columns, Not Now / Maybe? / custom / Done defaults, color-coded columns, card stamps) are essential vs. optional.]
- [NEEDS CLARIFICATION: Should stage-based boards operate on notes (one note = one card), inline todos, or both?]
- [NEEDS CLARIFICATION: Should the stage value live in a note's frontmatter property (e.g., `status:` by default, customizable to any property) or `#tags`?]
- [NEEDS CLARIFICATION: Is this a new layout inside Saved Views (`Notes` → `Board`/`Kanban` or a top-level `View As: Kanban` presentation)?]
