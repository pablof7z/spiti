# Decision: Saved Search Views Replacing Fixed Navigation

- **Slug**: saved-search-views
- **Decided**: 2026-12-13
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Verified dual-navigation redundancy on iPhone (5-tab bar + slide-over drawer) and a disconnected Search view that cannot filter richly or save views. |
| Evidence strength | strong | Grounded directly in Spiti+ source (`WorkspaceViews.swift`, `WorkspaceFilterModel.swift`, `SearchView.swift`, `TodosModel.swift`, `SeenChangeStore.swift`, `.household.json`) and Specs 020/026/028. |
| Value vs. inaction | strong | Eliminates parallel tab/sidebar navigation code across platforms and unlocks reusable household slices without adding more hardcoded tabs. |
| Feasibility / appetite | adequate | Option A fits a medium (2–3 week) appetite by reusing `WorkspaceFilterModel`, existing view renderers, and `SeenChangeStore`, while deferring arbitrary boolean trees and `created_at`. |
| Strategic fit | strong | Aligns with Constitution Principle III (simplest design for the household workflow, Markdown remains source of truth) and native iOS 26 sidebar/toolbar conventions. |
| Risk posture | adequate | Main risks (iPhone tap distance, non-technical UX complexity, checkbox-vs-note semantics) are mitigated by 1-tap top-bar Search, pre-seeded default views, and progressive disclosure; 3 product calls remain for spec kickoff. |

## Verdict & Rationale

**Go** with **Option A — Unified Sidebar + Progressive Faceted Views**. The codebase evidence is strong: Spiti+ already has the building blocks (`WorkspaceFilterModel`, `SeenChangeStore`, `.household.json`, and dedicated `Todos`/`Calendar`/`Contacts` renderers), and removing the iPhone bottom tab bar plus hardcoded sidebar tabs simplifies the app across all platforms. Cutting arbitrary nested `AND`/`OR`/parentheses, `created_at`, and 3 separate todo layouts from v1 keeps the UI approachable for non-technical household members and prevents scope blowout while still covering the core daily workflows.

## If go — Handoff to `$speckit-specify`

- **Problem**: Spiti+ has overlapping navigation chrome on iPhone (5-tab bottom bar + slide-over drawer) and hardcoded `Todos`/`Calendar`/`Contacts` destinations across platforms, while Search only supports text and tags and cannot save reusable filtered views.
- **Chosen approach**: **Unified Sidebar + Progressive Saved Views (Owner-Confirmed Scope)**:
  - **Navigation**: Remove the iPhone bottom tab bar and hardcoded `Todos`/`Calendar`/`Contacts` sidebar items across iPhone, iPad, and Mac. Rename the top `Notes` sidebar item to `Home` (the default view on open). Place a `Views` section in the sidebar above `Pinned`, pre-seeded with editable default `Todos`, `Calendar`, and `Contacts` views. Put a 1-tap Search button in the iPhone top bar and keep `Agent` in the sidebar/drawer.
  - **Progressive Search & Filter UX**:
    - *Level 1 (Casual)*: Search field + quick type pills (`All`, `Notes`, `Todos`, `Calendar`, `Contacts`) and recent `#tag` chips. Zero operators visible.
    - *Level 2 (Faceted)*: Native `Filter` pickers (`Status`, `Assigned` with multi-select OR + dynamic `Me`/`Unassigned`, `Path` prefix, `Date / Due` presets, `Tags` include/exclude, `Sort`, `View As`).
    - *Level 3 (Advanced Rule Builder)*: Tucked behind an explicit advanced disclosure so non-technical users do not stumble into it; exposes the full recursive `All` / `Any` nested group predicate tree (primarily optimized for Mac/power-user composition, functional on iPhone).
  - **View Layouts & Sidebar Indicators**: Support `Notes`, `Todos` (with all 3 layouts: `nested`, `grouped`, and `list`), `Calendar`, and `Contacts` renderers, plus per-view toggles for sidebar `matching items counter` and `unread items indicator` (backed by `SeenChangeStore`).
  - **Ownership**: Support both **Pin for everybody** (synced household-wide in `.household.json`, with `Assigned to Me` resolving dynamically per viewer) and **Pin for me** (personal saved/pinned views).
- **In scope / out of scope**:
  - *In scope*: Navigation unification across iPhone/iPad/Mac, `Home` rename, `Views` sidebar section (group + personal pinned views), progressive 3-tier Search with recursive `All`/`Any` predicate AST, simple `created_at` frontmatter timestamp on newly created notes (no migration/backfill required; KISS), all 3 todo layouts (`nested`, `grouped`, `list`), sidebar item counts and unread dots, reusing `Todos`/`Calendar`/`Contacts` renderers.
  - *Out of scope (v1)*: Automatic historical `created_at` migration/backfill across sync history, user-facing raw text query DSL as primary UX, contextual Calendar `[+]` date pre-fill (deferred follow-up).
- **Success metrics**: Casual `#marina` search in ≤2 interactions with zero operators visible; iPhone bottom tab bar removed with Search and default views reachable in 1–2 interactions; custom view (faceted or nested `All`/`Any`) saved as group or personal and reopened from sidebar `Views` in 1–2 taps; sidebar reflects open counts and unseen updates at a glance.
- **Carried-forward open questions**:
  - Storage detail for personal views ("Pin for me"): strictly local per device (like `seen-versions.json`) or synced per member across their own devices (Spec 033 identity)? (Technical/spec detail to settle in `$speckit-specify`.)
