# Decision: Fizzy-Style Kanban View

- **Slug**: kanban-view
- **Decided**: 2026-12-14
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | adequate | Direct owner need for stage-based triage across multi-step household projects; current views only show flat lists, grids, checklists, or dates. |
| Evidence strength | adequate | Verified 37signals Fizzy mechanics and confirmed clean fit with Spiti+'s existing Saved Views (`034`), card UI, and frontmatter index; awaits owner confirmation on 3 scoping choices. |
| Value vs. inaction | adequate | Upgrades Saved Views from passive filtered lists into an active triage surface without leaving Spiti+ or editing frontmatter by hand. |
| Feasibility / appetite | strong | Option A (medium appetite, 1–2 weeks) plugs directly into `SavedView`, `NotesCardGridView`, and `WorkspaceEntrySummary.frontmatterProperties`. |
| Strategic fit | strong | Natural extension of `034-saved-search-views`; preserves plain-Markdown source of truth (Constitution III) and avoids unapproved background mutations (Constitution I). |
| Risk posture | adequate | Mobile iPhone Kanban ergonomics and rotated-column accessibility are known risks with clear native SwiftUI mitigations; cutting auto-close and intra-column manual ranking contains scope. |

## Verdict & Rationale

**Go** — approved by Pablo on 2026-12-14. Proceed to `$speckit-specify` with **`View as: Kanban`** as a first-class Saved View presentation alongside `Notes`, `Todos`, `Calendar`, and `Contacts`, using one board filter plus per-column `key: value` (including `null`) frontmatter rules and Fizzy-style folded columns.

## If go — Handoff to `$speckit-specify`

- **Problem**: Household members managing multi-step projects in Spiti+ cannot scan items by workflow stage or move them between stages without opening each note to manually edit metadata.
- **Chosen approach**: Add `Kanban` as a fifth `View as:` presentation (alongside `Notes`, `Todos`, `Calendar`, and `Contacts`). The Saved View's filter defines which Markdown notes appear on the board. Each column defines a color, name, folded/expanded state, and one or more writable frontmatter `key: value` rules (including `null` for empty/absent and dynamic `assigned_to: me`). Left-to-right first matching column wins; an optional toggleable `Maybe?` catch-all column holds unmatched board notes. Moving a card (drag-and-drop on Mac/iPad, one-tap "Move to…" on iPhone) applies only the target column's explicit `key: value` pairs (setting values, removing `null` keys, leaving unmentioned keys untouched) while respecting note locks. Fresh Kanban views start with Fizzy-style defaults (`Not Now` folded, `Maybe?` expanded, `Done` folded).
- **In scope / out of scope**:
  - *In scope*: `View as: Kanban` Saved View presentation; board filter + per-column `key: value` / `null` matching and write-back; left-to-right first-match placement; toggleable `Maybe?` catch-all column; Fizzy-style folded peripheral column strips on Mac/iPad + accordion / single-expanded-column with one-tap "Move to…" on iPhone; color-coded columns; existing view Sort order within columns; accessibility and Light/Dark support.
  - *Out of scope*: Inline checklist items as cards (cards are Markdown notes); automatic background auto-close/postpone of stale notes; manual intra-column card ranking; agile metrics/swimlanes.
- **Success metrics**: One-action stage moves on Mac/iPad and iPhone; active stages stay scannable without horizontal sprawl or mobile clutter; moves produce clean, human-readable Markdown frontmatter edits that sync without conflicts.
- **Carried-forward open questions**:
  - Whether inline **"+ Add card"** inside a column should be included in v1 or deferred to a follow-up.
