# Decision: Split Panes (Horizontal and Vertical)

- **Slug**: split-panes
- **Decided**: 2026-12-14
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct daily-driver pain point raised by Pablo; confirmed that `WorkspaceSplitView` currently restricts Mac and iPad users to a single detail item at a time. |
| Evidence strength | adequate | Codebase architecture, editor isolation, SDK constraints, shortcut collisions, and guardrails are verified directly in source; user demand is grounded in owner request (other household members' demand is unverified). |
| Value vs. inaction | strong | Unlocks high-value multi-item workflows (note + note, Saved Views + note, Agent + note) on Mac and iPad while keeping single-pane mode unchanged. |
| Feasibility / appetite | adequate | Option A (recursive binary split tree, tightly scoped) fits a credible `medium` appetite (1–2 weeks) because `WorkspaceSidebarSelection` and per-view `SegmentedEditorSession` already decouple items and editor state. |
| Strategic fit | strong | Aligns with Spiti+'s native Mac/iPad workspace experience and Constitution Principles III & IV (clean ownership, reliable non-destructive Markdown edits). |
| Risk posture | adequate | Key risks—Mac Catalyst lacking `HSplitView`/`VSplitView`, per-pane header chrome under `no-custom-material-chrome`, and same-note concurrent editing—are identified and bounded by clear non-goals. |

## Verdict & Rationale

**Go** — confirmed by Pablo (2026-12-14) to proceed to `$speckit-specify` with **Option A: Recursive iTerm2-Style Split Panes + Tabs (Mac Catalyst v1, persisted per group, live-synced duplicate notes)**. All six scorecard criteria are `adequate` or `strong`, scoping v1 to Mac Catalyst keeps touch/iPad complexity out of the first milestone, and the underlying `WorkspaceSidebarSelection` and `SegmentedEditorSession` architecture supports multiple live items without a store rewrite.

## If needs-clarification

- N/A (verdict is `go`; minor scoping choices are carried forward to `$speckit-specify` and surfaced in the review note).

## If go — Handoff to `$speckit-specify`

- **Problem**: Mac Spiti+ users can only view one workspace item at a time, forcing constant context switching when comparing notes, working alongside Saved Views (Todos/Calendar/Contacts), or watching an Agent session edit a note.
- **Chosen approach**: Option A — Mac Catalyst workspace **tabs**, where each tab owns a recursive iTerm2-style binary split tree (horizontal and vertical splits, draggable dividers, minimum pane sizes), active-pane focus routing (sidebar, Quick Open, Back/Forward), keyboard shortcuts (`⌘T`, `⌘D`, `⇧⌘D`, `⌘W`, `⌥⌘Arrow`), local per-group layout persistence across launches, and live-synced edits when the same note is open in multiple panes. Zero extra tab/pane chrome when only 1 tab with 1 pane is open; compact native tab strip and per-pane headers when multiple tabs or panes exist.
- **In scope / out of scope**:
  - *In scope*: Mac Catalyst only for v1; tabs with per-tab recursive H/V split trees; any `WorkspaceSidebarSelection` item in any pane; draggable dividers; context menu & keyboard tab/split/focus/close; local per-group layout persistence across launches (with graceful fallback for deleted/moved notes); live-synced same-note editing and active-pane presence.
  - *Out of scope*: iPhone/iPad splits & tabs for v1, drag-to-rearrange or tear-off panes/tabs, cross-device layout sync, Android.
- **Success metrics**: Multi-item and multi-tab workflows work smoothly in one Mac window and restore across launches; single-tab single-pane mode has zero visual or shortcut regression; same-note edits stay live-synced across panes without cursor corruption; tab/split/focus/close actions take one shortcut or menu tap.
- **Carried-forward open questions**:
  - Choose exact tab-switching shortcuts (`⇧⌘[`/`⇧⌘]` and `⌃Tab`/`⌃⇧Tab`) without colliding with existing `⌘1`–`⌘3` (Home/Agent/Search) and `⌘[`/`⌘]` (Back/Forward).
