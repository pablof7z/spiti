# Concept: Saved Search Views Replacing Fixed Navigation

- **Slug**: saved-search-views
- **Created**: 2026-12-13
- **Recommended option**: Option A — Unified Sidebar + Progressive Faceted Views

## Options

### Option A — Unified Sidebar + Progressive Faceted Views

- **Sketch**: Remove the iPhone bottom tab bar and the hardcoded `Todos`, `Calendar`, and `Contacts` top-level sidebar items across iPhone, iPad, and Mac. Replace them with a `Views` section in the sidebar/drawer above `Pinned` and `Notes`, pre-seeded with editable default views (`Todos`, `Calendar`, `Contacts`) so existing workflows work immediately. Put a 1-tap Search button in the iPhone top bar (and keep Search in the Mac/iPad sidebar and `⌘K`) that opens a progressive Search screen:
  - **Level 1 (Casual)**: Search field + quick type pills (`All`, `Notes`, `Todos`, `Calendar`, `Contacts`) and recent `#tag` chips. No operators or rules shown.
  - **Level 2 (Structured Facets)**: A `Filter` button reveals familiar native controls: `Status` (for todos: Open / Done / All), `Assigned` (multi-select: Me, Unassigned, specific members — multi-select acts as `OR`), `Path` (prefix picker, e.g. `/projects/move-to-platy-gialos`), `Date / Due` (presets: Overdue, Today, Next 7 days, Past 7 days, Has date), `Tags` (Include any / Exclude any), plus `Sort` and `View As` (`Notes`, `Todos`, `Calendar`, `Contacts`).
  - **Level 3 (Save as View)**: A `Save View` action names the search, lets the user toggle `Show item count` and `Show unread dot` in the sidebar, and pins it under `Views`. Reuses the existing `Todos`, `Calendar`, and `Contacts` renderers and `SeenChangeStore` unseen tracking.
- **Appetite**: medium (2–3 weeks)
- **Trade-offs**:
  - **Wins**: Eliminates dual iPhone navigation and unifies all platforms around one sidebar model. Covers ~90% of real household filters (including `Assigned: Me or Unassigned` and include/exclude tag lists) with zero boolean syntax for non-technical users. Reuses existing `WorkspaceFilterModel`, `TodosView`, `CalendarView`, `ContactsView`, and `SeenChangeStore`.
  - **Sacrifices**: Does not support arbitrary cross-field `OR` / nested parentheses (e.g. `created <= 7d ago OR due >= 7d from now`) or `created_at` in v1. Moves `Todos`, `Calendar`, and `Contacts` from 1-tap iPhone bottom tabs to edge-swipe/tap in the sidebar drawer (2 taps).
  - **Risks**: Removing the bottom tab bar may feel slower on iPhone if opening the drawer is not effortless; pre-seeded default views must feel immediately obvious.
- **Rabbit holes**:
  - Trying to support arbitrary nested `AND`/`OR` visual rule trees before proving household users need them.
  - Adding `created_at` timestamps across the Rust sync engine and legacy notes before validating whether `updated_at` and `due`/`date` are sufficient.
  - Building 3 separate todo layouts (`nested`, `grouped`, `list`) and calendar contextual `[+]` date creation in the same wave instead of reusing the existing renderers first.

### Option B — Full Progressive Rule Builder + Multi-Layout Views

- **Sketch**: Everything in Option A, plus a Finder/Reminders-style progressive "Advanced Rules" drawer that reveals 1-level (or nested) `All` / `Any` condition groups for cross-field `OR` logic (such as `created_at <= TODAY - 7 days OR due >= TODAY + 7 days`), relative date math, a new `created_at` timestamp persisted for notes, three selectable todo layouts (`Nested`, `Grouped`, `List` with item counts), and Calendar mode options (`Agenda` vs `Monthly` where tapping a day opens that day's items and `[+]` pre-fills the selected date).
- **Appetite**: large (5–8 weeks)
- **Trade-offs**:
  - **Wins**: Delivers the full expressive power sketched in the intake, including cross-field `OR`, `created_at`, and view-level layout customization.
  - **Sacrifices**: Substantially higher design, engineering, and accessibility-testing surface across iPhone, iPad, and Mac. Requires a metadata/sync change for `created_at` and a custom visual boolean editor that is hard to make friendly on a narrow iPhone screen.
  - **Risks**: Over-building for hypothetical queries that non-technical household members rarely create, while delaying the core navigation simplification by weeks.
- **Rabbit holes**:
  - Visual boolean tree editing on compact iPhone screens at Accessibility Dynamic Type sizes.
  - Reconciling note-level properties (`created_at`, `type`, `due`) with checkbox-level todo items (`status`, per-line tags/mentions) inside arbitrary `OR` expressions.
  - Maintaining 3 todo presentation modes plus 2 calendar modes with contextual creation across all platforms.

### Option C — Keep iPhone Bottom Tab Bar; Add Saved Search Views Incrementally

- **Sketch**: Keep Spec 020's 5-tab iPhone bottom bar (`Notes`, `Todos`, `Calendar`, `Contacts`, `Search`) intact for now. Upgrade `Search` with Option A's progressive faceted filters and `Save View` action, pinning custom saved views into a new `Views` section in the sidebar/drawer above `Pinned`. Only revisit removing the bottom tab bar after household members use custom views in daily practice.
- **Appetite**: small–medium (1–2 weeks)
- **Trade-offs**:
  - **Wins**: Zero regression in 1-tap thumb reach for daily iPhone `Todos`/`Calendar`/`Contacts`/`Search`; lowest risk and fastest time to value.
  - **Sacrifices**: Leaves dual navigation chrome on iPhone and keeps `Todos`, `Calendar`, and `Contacts` as hardcoded special cases rather than true views, failing the core simplification goal.
  - **Risks**: Hardcoded tabs and saved views drift in behavior, creating two ways to reach the same data and confusing users about why `Todos` is in the tab bar while "My Move Tasks" is in the sidebar.

## Recommendation

Recommend **Option A — Unified Sidebar + Progressive Faceted Views**.

It directly satisfies the core architectural and UX goals: one clean navigation model across iPhone, iPad, and Mac (subtracting the redundant bottom tab bar and hardcoded tabs first), a progressive search experience that stays effortless for casual `#marina` lookups while supporting multi-facet saved views with sidebar counts and unread indicators, and a realistic 2–3 week appetite built on Spiti+'s existing `WorkspaceFilterModel`, `SeenChangeStore`, and view renderers.

Explicit pushback baked into Option A:
1. **Cut arbitrary nested `AND`/`OR`/parentheses and raw query syntax from v1.** Multi-select within a facet (`Assigned: Me or Unassigned`, `Tags: include #a, #b / exclude #c, #d`) handles the common `OR` cases cleanly with native iOS pickers. Cross-field `OR` groups can be added as an Option B follow-up only if real household usage hits the ceiling.
2. **Defer `created_at` filtering.** Notes do not currently store `created_at`; use `updated_at`, `due`, and `date` in v1 rather than adding sync-layer timestamp migration to a navigation/search release.
3. **Reuse existing `Todos`, `Calendar`, and `Contacts` renderers first.** Do not build 3 separate todo layouts (`nested`/`grouped`/`list`) in v1; ship the existing nested todo view (plus `Notes` list view) and existing Month/Week calendar first, then add `grouped` or calendar `[+]` date pre-fill as focused follow-ups if needed.

## Out of Scope (for the recommended option)

- Arbitrary nested boolean query trees (`AND`/`OR`/parentheses) and a user-facing text query DSL.
- Adding `created_at` note metadata or backfilling creation timestamps in `notes-peer`.
- Three distinct todo layout modes (`nested`, `grouped`, `list`) in v1 (keep existing nested todo view + standard notes list).
- Contextual Calendar `[+]` note creation with pre-filled dates (good follow-up, not required to unify navigation and saved views).
- Redesigning the note editor or changing how Markdown checkboxes work.

## Assumptions to Validate

- Household members accept 1-tap top-bar Search + edge-swipe/button sidebar drawer on iPhone in exchange for removing the 5-tab bottom bar.
- Pre-seeded default views (`Todos`, `Calendar`, `Contacts`) in the sidebar `Views` section preserve discoverability for existing users.
- A single ownership model for saved views (either synced household-wide in `.household.json` or personal per-device — to be decided before specification) is clear and predictable for household members.
- Checkbox-based todos inside notes can be cleanly exposed as `Type: Todos` (filtering open/done checkboxes with page+item tags/mentions/path/due) without inventing a separate `type: todo` note format.
