# Feature Specification: Saved Search Views Replacing Fixed Navigation

**Feature Branch**: `034-saved-search-views`

**Created**: 2026-12-13

**Status**: Draft

**Input**: User description: "Replace the iPhone bottom tab bar and hardcoded Todos, Calendar, and Contacts sidebar items with a unified Home + Views + Pinned + Notes sidebar model, a 3-tier progressive Search and Filter experience (casual lookup, structured facets, and tucked-away recursive All/Any rule groups), group-pinned and personal saved views with dynamic 'Me' assignment, all three todo layouts (nested, grouped, list), sidebar matching-item counters and unread indicators, and simple created_at timestamps on newly created notes."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Unified Navigation and Pre-Seeded Views (Priority: P1)

As a household member using Spiti+ on iPhone, iPad, or Mac, I want one unified sidebar navigation model without a separate iPhone bottom tab bar or hardcoded Todos, Calendar, and Contacts tabs, so the app feels simpler across devices while keeping my everyday destinations immediately available.

**Why this priority**: Unifying navigation is the structural foundation of this feature. Removing the redundant bottom tab bar and hardcoded sidebar destinations first ensures that built-in household views and custom saved views share one consistent place and behavior.

**Independent Test**: Open Spiti+ on iPhone, iPad, and Mac. Verify there is no bottom tab bar on iPhone, a one-tap Search button sits in the iPhone top bar, the top sidebar destination is labeled `Home` (the default screen on open), `Agent` remains reachable from the sidebar/drawer, and a `Views` section sits directly above `Pinned` pre-seeded with editable `Todos`, `Calendar`, and `Contacts` views. Open each default view and confirm it displays the household's todos, calendar events, and contacts.

**Acceptance Scenarios**:

1. **Given** Spiti+ opens on iPhone, **When** the member views the main screen, **Then** no bottom tab bar is shown, the app opens on `Home`, a one-tap Search control is visible in the top bar, and opening the sidebar drawer reveals `Home`, `Agent`, `Views`, `Pinned`, and the household notes tree.
2. **Given** Spiti+ opens on iPad or Mac, **When** the member views the sidebar, **Then** the hardcoded `Todos`, `Calendar`, and `Contacts` top-level items are absent, the top destination is labeled `Home`, and a `Views` section appears directly above `Pinned`.
3. **Given** a household opens Spiti+ for the first time after upgrading or creating a new group, **When** the member opens the sidebar, **Then** the `Views` section is pre-seeded with three editable default views (`Todos`, `Calendar`, and `Contacts`) so existing workflows continue without manual setup.
4. **Given** a member taps any view in the `Views` section, **When** the view opens, **Then** it displays matching household items using that view's configured layout, and tapping an item opens its source note with Back returning to the view cleanly.

---

### User Story 2 - Progressive Search for Casual Lookups and Faceted Filtering (Priority: P1)

As a non-technical household member, I want Search to start completely simple for everyday lookups like searching `#marina`, while letting me progressively add structured filters (type, status, assignee, folder path, dates, tags, sort, and layout) without ever facing raw query syntax.

**Why this priority**: Casual lookups are the most frequent search task in a household app. If Search feels intimidating or cluttered out of the gate, non-technical members will avoid it.

**Independent Test**: Tap Search on iPhone or Mac. Confirm the initial screen shows only a search field, quick type pills (`All`, `Notes`, `Todos`, `Calendar`, `Contacts`), recent hashtag chips (such as `#marina`), and recent items, with zero boolean operators or parentheses visible. Type or tap `#marina` and verify matching results appear immediately. Then open Filter, select Type `Todos`, Status `Open`, Assigned `Me` and `Unassigned`, a folder path prefix, and include/exclude tags, and confirm results update live.

**Acceptance Scenarios**:

1. **Given** a member opens Search, **When** no advanced filters are active, **Then** the screen displays only a plain search box, quick type pills, recent `#tag` chips, and recent items, with no boolean operators, rule trees, or query syntax visible.
2. **Given** a member types `#marina` or taps the `#marina` tag chip, **When** results load, **Then** all matching household items tagged `#marina` appear in 2 or fewer interactions.
3. **Given** a member opens the structured Filter controls, **When** they choose facets such as Type (`Notes`, `Todos`, `Calendar`, `Contacts`), Todo Status (`Open`, `Done`, `All`), Assigned (`Me`, `Unassigned`, or specific household members), Path (starting-with folder prefix), Date/Due/Created presets, or Tags (include any / exclude any), **Then** active filter chips appear cleanly and results narrow to matching items.
4. **Given** a member selects multiple values within a single facet (for example, Assigned `Me` and `Unassigned`, or Tags include `#option1` and `#option2` while excluding `#option3` and `#option4`), **When** the filter evaluates, **Then** multiple included values within the same field match if any of them matches (OR), excluded values reject any item carrying them (NOT), and distinct facets combine together (AND).
5. **Given** a member sets a Path filter to `/projects/move-to-platy-gialos`, **When** the filter evaluates, **Then** it matches both the note at `/projects/move-to-platy-gialos` and any descendant note whose path starts with `/projects/move-to-platy-gialos/`.
6. **Given** a member changes Sort order (for example, Due date descending, Due date ascending, Most recent, Created date, or Name) or View As (`Notes`, `Todos`, `Calendar`, `Contacts`), **When** applied, **Then** the results immediately reorder and render in the chosen presentation.

---

### User Story 3 - Saving and Pinning Views for Everybody or for Me (Priority: P1)

As a household member, I want to save a filtered search as a named View, choose whether to pin it for everybody in the household or just for myself, and enable a matching-item counter and unread-items indicator in the sidebar so important slices stay one tap away.

**Why this priority**: Turning ad-hoc searches into reusable sidebar views with live counts and unread indicators is what replaces fixed navigation and unlocks tailored household workflows.

**Independent Test**: Build a filtered search, tap Save View, name it "Move Tasks", enable both the matching-item counter and unread indicator, and choose "Pin for everybody". Verify it appears in the sidebar `Views` section with a live count and unread dot when a collaborator edits a matching item. Confirm a second household member sees the same view in their sidebar with `Assigned: Me` automatically matching the second member instead of the creator. Then save a second view with "Pin for me" only and confirm it appears only for the creator, not for other household members.

**Acceptance Scenarios**:

1. **Given** a member has configured a search and filters, **When** they choose Save View, **Then** they can set a view title, choose whether to "Pin for everybody" (household-shared) and/or "Pin for me" (personal), and toggle "Show matching items count" and "Show unread items indicator".
2. **Given** a view is saved with "Pin for everybody" and includes an `Assigned: Me` condition, **When** two different household members open that view on their respective devices, **Then** both members see the view in their sidebar `Views` section, and `Me` dynamically resolves to whoever is currently viewing it.
3. **Given** a view is saved with "Pin for me" only, **When** another household member syncs the household, **Then** the personal view appears only for its creator and does not clutter other members' sidebars.
4. **Given** a pinned view has "Show matching items count" enabled, **When** matching items are added, completed, or edited, **Then** the trailing number next to the view in the sidebar updates to reflect the current matching count.
5. **Given** a pinned view has "Show unread items indicator" enabled, **When** a collaborator modifies a note matching that view, **Then** an unread indicator appears on that view row in the sidebar and clears once the member has read the matching changed notes.
6. **Given** a member wants to adjust or remove a saved view, **When** they open the view's menu or sidebar context menu, **Then** they can edit its filters/settings, rename it, reorder it, unpin it, or delete it (with clear distinction between deleting a personal view vs deleting a shared household view).

---

### User Story 4 - View Layouts for Todos, Notes, Calendar, and Contacts (Priority: P2)

As a household member, I want each saved view to render its matching items in the layout that fits the task, including `nested`, `grouped`, and `list` options for todo views, so I can inspect a project's checklists in full hierarchy, as a flat list per page, or as a compact page summary.

**Why this priority**: Different household workflows call for different visual density. Supporting all three todo layouts alongside Notes, Calendar, and Contacts makes saved views genuinely versatile without forcing one presentation on every query.

**Independent Test**: Create a todo view over a project containing nested and linked sub-note checkboxes. Switch the view's layout between `Nested`, `Grouped`, and `List` and verify: `Nested` shows indented parent/child checkbox hierarchy under each page heading; `Grouped` shows all matching checkboxes flat (no indentation) under each page heading; `List` shows one compact row per matching page with its title, matching open-item count, and navigation chevron that opens the page. Verify `Notes`, `Calendar`, and `Contacts` views render using their respective note list, calendar (month/week/agenda), and contact list layouts.

**Acceptance Scenarios**:

1. **Given** a saved view has `View As: Todos` with layout `Nested`, **When** opened, **Then** matching todos appear under their source page headings with full inline and linked child indentation preserved.
2. **Given** a saved view has `View As: Todos` with layout `Grouped`, **When** opened, **Then** matching todos appear grouped under their source page headings with checkboxes displayed flat at a single level (no nested indentation).
3. **Given** a saved view has `View As: Todos` with layout `List`, **When** opened, **Then** each matching page appears as a single summary row displaying the page title, matching item count, and disclosure chevron; tapping a row opens that page.
4. **Given** a saved view has `View As: Calendar`, **When** opened, **Then** matching dated items (`date`, `due`, `date-range`) appear in the calendar presentation, and users can switch between its supported calendar display modes (such as Month and Agenda/Week) and navigate to any day's items.
5. **Given** a saved view has `View As: Contacts` or `View As: Notes`, **When** opened, **Then** matching items render in the contact list or standard note list presentation respectively.

---

### User Story 5 - Advanced Nested Rule Composition (`All` / `Any` Groups) (Priority: P2)

As a power user organizing household projects (primarily on Mac, and also accessible on iPhone), I want an opt-in advanced rule builder tucked behind progressive disclosure so I can express complex combinations like `todo items not done, assigned to me or unassigned, under /projects/move-to-platy-gialos, where (created in the past 7 days OR due within 7 days), tagged option1 or option2` without complicating the interface for casual users.

**Why this priority**: Power users setting up shared household views need cross-field OR logic and relative date conditions, while non-technical household members must remain shielded from that complexity unless they deliberately open it.

**Independent Test**: Open Search, enter the Filter controls, and confirm nested `All`/`Any` rule groups are hidden by default. Deliberately open the Advanced Rules disclosure. Construct a nested condition combining top-level `All` rules (Type = Todo, Status != Done, Assigned in [Me, Unassigned], Path starts with `/projects/move-to-platy-gialos`, Tags in [#option1, #option2]) with a nested `Any` group (`created_at >= TODAY - 7 days` OR `due <= TODAY + 7 days`). Save and pin the view, verify it matches items satisfying either branch of the `Any` group while rejecting items failing any top-level `All` condition, and verify another member can open and use the saved view without ever seeing the rule builder.

**Acceptance Scenarios**:

1. **Given** a casual member is searching or using basic filters, **When** they browse the Search and Filter screens, **Then** recursive `All`/`Any` group controls are not shown unless the member explicitly expands the Advanced Rules option.
2. **Given** a member opens Advanced Rules, **When** they add nested `All` (AND) and `Any` (OR) condition groups, **Then** they can combine any supported fields across groups to arbitrary nesting depth.
3. **Given** a rule uses a relative date condition (such as `TODAY - 7 days` or `TODAY + 7 days` with `<=`, `<`, `=`, `>=`, `>`), **When** the view is evaluated on any future calendar day, **Then** `TODAY` resolves dynamically against the current local date.
4. **Given** a saved view was built using Advanced Rules, **When** a non-technical household member taps that view in the sidebar, **Then** the view opens directly to its matching results without exposing the rule editor unless they explicitly choose to edit the view's filters.

---

### User Story 6 - Creation Timestamp (`created_at`) on New Notes (Priority: P3)

As a household member creating views that filter or sort by recently created items, I want newly created notes to record a creation timestamp automatically in a simple way without requiring automatic migration of older notes.

**Why this priority**: Enables `created_at` filtering and sorting on new notes while keeping the implementation simple (no complex historical sync backfill).

**Independent Test**: Create a new note in Spiti+, verify its creation timestamp is recorded and readable, and verify a saved view filtering `created_at` within the past 7 days includes the new note. Verify an older note without a `created_at` value does not crash or falsely match a strict `created_at` range filter.

**Acceptance Scenarios**:

1. **Given** a member creates a new note, **When** the note is saved, **Then** its creation timestamp (`created_at`) is recorded automatically in the note's metadata while keeping the note's Markdown human-readable and editable.
2. **Given** an existing older note has no `created_at` metadata, **When** a view evaluates a `created_at` filter, **Then** the note is handled gracefully (excluded from `created_at` range comparisons rather than causing an error, and ordered deterministically at the end when sorting by `created_at`).

---

### Edge Cases

- **No matching items**: Opening a saved view with zero matches shows a clear empty state with quick actions to edit filters or clear temporary search refinements.
- **Todo item vs note-level filtering**: A single note can contain both open and completed checkboxes with different per-item tags and mentions. When a view targets `Todos`, status (`open`/`done`), tags, and assignees evaluate at the checkbox item level (inheriting page-level tags, assignee, path, due date, and `created_at`), so completed checkboxes do not leak into an `open` todo view even if the same page has other open checkboxes.
- **Deleted or moved path prefix**: If a folder or note referenced by a view's `path` filter is deleted or renamed, the view remains valid and safely returns zero matches instead of crashing, and editing the view lets the user pick a new path.
- **Deleting all pre-seeded views**: If a household deletes or unpins all views (including the pre-seeded `Todos`, `Calendar`, and `Contacts` views), the sidebar remains valid and offers a clear way to create a new view or restore default views.
- **Group view edited concurrently or offline**: Changes to household-shared views work offline and converge cleanly when devices reconnect without losing existing notes or corrupting other views.
- **Duplicate view names**: Personal and group views with the same name remain distinguishable (for example, by section or badge in management UI) and do not overwrite each other.
- **Dynamic `Me` when unlinked or switching groups**: Switching household groups reloads that group's shared views and recalculates `Me` for the member's identity in the active group.
- **Accessibility and small screens**: All navigation, Search, Filter, and Saved View flows remain usable with VoiceOver, Dynamic Type (including accessibility text sizes), and Light/Dark appearances on compact iPhone screens without clipped controls.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The app MUST remove the compact iPhone bottom tab bar and remove the hardcoded `Todos`, `Calendar`, and `Contacts` top-level sidebar destinations across iPhone, iPad, and Mac.
- **FR-002**: The app MUST rename the top-level `Notes` sidebar destination to `Home` (the default destination when the app opens), keep `Agent` accessible from the sidebar/drawer, and provide a one-tap Search trigger in the compact iPhone top bar (while keeping Search reachable via sidebar and keyboard shortcuts on iPad and Mac).
- **FR-003**: The sidebar (and compact iPhone slide-over drawer) MUST display a `Views` section directly above `Pinned` and the notes tree, listing pinned household-shared and personal saved views.
- **FR-004**: New and upgraded households MUST be pre-seeded with three editable default household views (`Todos`, `Calendar`, and `Contacts`) in the `Views` section so existing household workflows remain available immediately.
- **FR-005**: Opening Search MUST present a casual-first interface (Tier 1) containing only a search text field, quick type pills (`All`, `Notes`, `Todos`, `Calendar`, `Contacts`), recent hashtag chips, and recent items, with zero boolean operators, parentheses, or rule-tree controls visible.
- **FR-006**: Search MUST progressively reveal structured filter controls (Tier 2) supporting:
  - Item type (`Notes`, `Todos`, `Calendar`, `Contacts`)
  - Todo status (`Open`, `Done`, `All`)
  - Assignee (`Me` dynamic to current viewer, `Unassigned`, and any household member, with multi-select OR)
  - Path prefix (always matching the path itself and all descendants starting with that path)
  - Tags (include any from a set, and exclude any from a set)
  - Dates (`due`, `date`, `date-range`, `updated_at`, and `created_at` with common presets and relative day offsets such as `TODAY - N days` / `TODAY + N days`)
  - Sort order and direction (e.g., due date ascending/descending, updated date, created date, name, item count)
  - View presentation (`Notes`, `Todos`, `Calendar`, `Contacts`)
- **FR-007**: Search MUST provide an opt-in Advanced Rules editor (Tier 3), hidden behind an explicit disclosure so casual users do not encounter it by accident, allowing recursive `All` (AND) and `Any` (OR) nested condition groups across all supported filter fields.
- **FR-008**: Filter evaluation MUST support list-membership semantics where matching against a list of values succeeds if any listed value matches (OR), and negating a list of values succeeds only if none of the listed values match (NOR).
- **FR-009**: Users MUST be able to save any configured search as a named Saved View and choose whether to "Pin for everybody" (synced across the household group) and/or "Pin for me" (personal saved view).
- **FR-010**: Household-shared saved views MUST sync across all household members' devices, evaluate dynamic references like `Me` relative to each viewing member, and preserve human-readable, editable household Markdown notes as the source of truth.
- **FR-011**: Each Saved View MUST support optional sidebar display toggles for:
  - **Matching items counter**: displays the live count of items currently matching the view on the trailing side of its sidebar row.
  - **Unread items indicator**: displays an unread indicator on the sidebar row whenever one or more matching items have unseen collaborator changes, clearing when those items are read.
- **FR-012**: Saved Views with `Todos` presentation MUST support three selectable layouts:
  - **Nested**: grouped by source page heading with full inline and linked child checkbox indentation.
  - **Grouped**: grouped by source page heading with matching checkboxes flattened to a single indent level.
  - **List**: compact list of matching pages displaying each page's title, matching item count, and navigation chevron to open the page.
- **FR-013**: Saved Views with `Notes`, `Calendar`, and `Contacts` presentations MUST render matching items using the app's note list, calendar, and contact list views respectively, with tapping any item navigating to its source note and Back returning to the view with state intact.
- **FR-014**: Users MUST be able to edit, rename, reorder, unpin, and delete saved views, and delete/modify actions MUST clearly indicate whether the change affects only the current user or the entire household.
- **FR-015**: Newly created notes MUST automatically record a `created_at` timestamp in their metadata without requiring automatic historical backfill of pre-existing notes; older notes lacking `created_at` MUST be handled gracefully during filtering and sorting.
- **FR-016**: All saved-view evaluation, sidebar counts, unread indicators, and personal/group view edits MUST work offline and reconcile cleanly once connectivity resumes.
- **FR-017**: Saved views and search results MUST respect existing note permissions and read-only/locked note states (locked notes remain read-only when viewed or interacted with from any saved view).

### Key Entities *(include if feature involves data)*

- **Saved View**: A named, reusable query and presentation configuration. Key attributes: unique identifier, title, optional icon, scope (`household` for "Pin for everybody" vs `personal` for "Pin for me"), pin state, sort order/direction, presentation type (`note`, `todo`, `calendar`, `contact`), layout option (e.g., `nested`, `grouped`, `list` for todos; display mode for calendar), sidebar options (`showMatchingCount`, `showUnreadIndicator`), display order, and root filter expression.
- **Filter Expression (Condition Group)**: A recursive logical node representing either an `All` (AND) group, an `Any` (OR) group, or a leaf Filter Rule.
- **Filter Rule**: A single predicate targeting a field (`type`, `status`, `assigned`, `path`, `tags`, `due`, `date`, `date-range`, `created_at`, `updated_at`, `text`, or custom note property), an operator (`is`, `is not`, `in`, `not in`, `starts with`, `before`, `on or before`, `after`, `on or after`, `exists`, `is empty`), and a static or dynamic value (such as `current_user`, `unassigned`, or `TODAY +/- N days`).
- **View Evaluation Result**: The live, computed set of matching notes or todo items for a Saved View in the active household, along with its total matching count and whether any matching item currently has unseen collaborator changes for the viewing member.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A non-technical household member can open Search and find items tagged `#marina` in 2 or fewer interactions, with zero boolean operators or rule-tree controls visible on screen.
- **SC-002**: Compact iPhone eliminates the 5-tab bottom bar (0 bottom tabs) while keeping Search reachable in 1 tap from the top bar and any pinned View reachable in 2 interactions (drawer open + tap).
- **SC-003**: A household member can define a multi-facet filter (type, status, assignee, path prefix, date, and tags), save it as a pinned view for everybody or for themselves, and reopen it from the sidebar `Views` section in under 30 seconds on first try.
- **SC-004**: 100% of pre-seeded default views (`Todos`, `Calendar`, `Contacts`) are present immediately on upgrade or new household creation so existing users experience zero loss of access to todos, calendar, or contacts.
- **SC-005**: When a collaborator edits a note matching a household-shared pinned view, other household members see the updated matching count and unread indicator in their sidebar after sync without manually refreshing or reopening the view.
- **SC-006**: A power user can compose and save a nested `All`/`Any` rule with relative date offsets (such as `created_at >= TODAY - 7 days OR due <= TODAY + 7 days`) and switch a todo view across all three layouts (`nested`, `grouped`, `list`) with 100% accurate filtering and counts.
- **SC-007**: All updated navigation, Search, Filter, and Saved View screens pass accessibility checks in Light and Dark appearances and at Accessibility Dynamic Type sizes without clipped or unreachable controls.

## Assumptions

- Household-shared views ("Pin for everybody") belong to the active household group and sync to all members of that group; personal views ("Pin for me") are private to the creating user (stored per-device or per-member according to the plan, never visible to other household members).
- `created_at` is recorded automatically on newly created notes in standard human-readable metadata and hidden from default collapsed note summaries (alongside existing auto-hidden metadata) so it does not add visual clutter; no automatic migration or backfill of older notes is needed.
- Pre-seeded default views (`Todos`, `Calendar`, `Contacts`) are regular editable household views, not special hardcoded code paths, so households can rename, reorder, customize, or delete them like any other view.
- Deep recursive `All`/`Any` rule composition is primarily a Mac/power-user workflow; it must still function cleanly on iPhone when explicitly opened, even if compact screens require vertical scrolling for nested groups.
- Contextual Calendar `[+]` note creation with pre-filled dates is deferred to a focused follow-up after this feature ships.
