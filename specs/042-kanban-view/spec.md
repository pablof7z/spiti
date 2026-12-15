# Feature Specification: Fizzy-Style Kanban View

**Feature Branch**: `042-kanban-view`

**Created**: 2026-12-14

**Status**: Draft

**Input**: User description: "Add a Fizzy-style Kanban view as a fifth View as presentation alongside Notes, Todos, Calendar, and Contacts. One board filter selects matching Markdown notes as cards; each column defines writable frontmatter key/value rules (including empty/null and dynamic Me). Left-to-right first match wins, with a toggleable Maybe? catch-all column. Moving a card applies only the target column's explicit keys. Fizzy-inspired folded peripheral columns on Mac/iPad and uncluttered accordion with one-tap Move on iPhone."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - View Matching Notes as a Fizzy-Style Kanban Board (Priority: P1)

As a household member organizing a multi-step project in Spiti+, I want to choose **Kanban** as a **View as** option (alongside Notes, Todos, Calendar, and Contacts) so I can see matching Markdown notes grouped into calm, color-coded workflow columns with peripheral stages tucked out of the way until I need them.

**Why this priority**: Rendering matching notes into Fizzy-style columns is the core visual capability of the feature. Without a calm, readable board across Mac, iPad, and iPhone, nothing else in the workflow delivers value.

**Independent Test**: Open any Saved View (or create a filtered search such as `path=/projects/spiti` and `#dev`), open the display menu, and select **View as: Kanban**. Verify the board initializes with Fizzy starter columns (`Not Now` folded, `Maybe?` expanded, `Done` folded). On Mac/iPad, confirm folded columns appear as narrow vertical strips showing their title and card count, and clicking a folded strip expands it while an expanded column can be folded back. On iPhone, confirm columns render as a clean vertical accordion / single-expanded-column view where cards remain full-width and readable. Tap any card to open its note, then navigate back and confirm the board returns cleanly.

**Acceptance Scenarios**:

1. **Given** a member opens a Saved View's display menu, **When** they open the **View as** submenu, **Then** **Kanban** appears alongside **Notes**, **Todos**, **Calendar**, and **Contacts**.
2. **Given** a member switches a view to **View as: Kanban** for the first time, **When** the board loads, **Then** it starts with three Fizzy-style starter columns: **Not Now** (matching `status: not-now`, folded by default), **Maybe?** (catch-all for unmatched notes, expanded by default), and **Done** (matching `status: done`, folded by default).
3. **Given** a Kanban view is open on Mac or iPad, **When** a column is folded, **Then** it renders as a slim vertical strip displaying the column's color accent, title, and matching card count; tapping the strip expands the column, and tapping the fold control on an expanded column folds it back.
4. **Given** a Kanban view is open on compact iPhone, **When** the member browses the board, **Then** columns appear as full-width collapsible sections (showing color accent, title, and card count) with one column expanded at a time by default so cards stay legible without cramped horizontal scrolling.
5. **Given** a column contains matching Markdown notes, **When** displayed, **Then** each card shows the note's icon (if set), title, short preview, due badge (if set), assignee indicator (if set), and tags, ordered by the view's configured **Sort** setting; tapping a card opens its note and navigating back returns to the board.

---

### User Story 2 - Move Cards Across Columns with Predictable Frontmatter Write-Back (Priority: P1)

As a household member triaging project notes, I want to drag a card (on Mac/iPad) or use a quick "Move to…" action (on iPhone, Mac, and iPad) to move a note into another column, automatically updating only the frontmatter properties defined on that target column while keeping the Markdown file clean and human-readable.

**Why this priority**: Direct, one-gesture stage movement is what turns a Kanban board from a passive display into an active triage tool.

**Independent Test**: Configure a Kanban view for `path=/projects/spiti` + `#dev` with Column 1 (`assigned_to: me`), Column 2 (`assigned_to: empty`, `status: research`), and Column 3 (`assigned_to: dev-agent`, `status: implement`). Verify a note tagged `#dev` with `assigned_to: <current member>` appears in Column 1. Drag it (or choose "Move to…") to Column 2 and verify its Markdown frontmatter now has `assigned_to` removed and `status: research` set, and the card appears in Column 2. Move it back to Column 1 and verify `assigned_to` is set to the current member while `status: research` remains untouched. Attempt to move a locked note and verify the move is blocked with a clear message and the file is unchanged.

**Acceptance Scenarios**:

1. **Given** a note matches a board's filter and satisfies all `key: value` rules of one or more columns, **When** the board evaluates placement, **Then** the note appears in the **first matching column from left to right** (appearing in at most one column).
2. **Given** a card is dragged to (or moved via "Move to…" into) a target column, **When** the move completes, **Then** the system updates the note's YAML frontmatter by setting every non-empty `key: value` defined on the target column, removing every `empty`/`null` key defined on the target column, and leaving all unmentioned frontmatter keys untouched.
3. **Given** a column rule specifies `assigned_to: me` (dynamic current user), **When** a member views the board, **Then** it matches notes assigned to that member; **When** that member moves a card into that column, **Then** the note's `assigned_to` frontmatter is written with that member's household identity.
4. **Given** a note is locked (`lock: true`), **When** a member tries to drag or move its card to another column, **Then** the move is refused with a clear explanation and the note remains unmodified.
5. **Given** a card is moved on one device (online or offline), **When** household devices sync, **Then** the updated frontmatter propagates cleanly to other members and their open Kanban boards reflect the card's new column.

---

### User Story 3 - Configure Columns, Matching Rules, Colors, and the `Maybe?` Toggle (Priority: P1)

As a household organizer setting up a shared or personal board, I want to add, rename, color, reorder, fold, and delete columns, define one or more frontmatter `key: value` (or `empty`) rules per column, and toggle the **Maybe?** catch-all column on or off so the board matches my exact workflow.

**Why this priority**: Supporting custom multi-property columns (like handoffs between household members and agents) and toggling the catch-all column is essential to the agreed design.

**Independent Test**: Open a Kanban view's options menu, open **Columns**, add a new column named "Research" with a color accent and two rules (`assigned_to: empty` and `status: research`), reorder it ahead of another column, and save. Verify notes matching both rules move into "Research" immediately and column order dictates first-match precedence. Toggle **Show "Maybe?" column** off and verify unmatched board notes disappear from the board without modifying those notes; toggle it back on and verify they reappear in `Maybe?`. Save the view as household-shared and verify a second member receives the exact column configuration.

**Acceptance Scenarios**:

1. **Given** a member opens a Kanban view's options menu, **When** they open the column configuration editor, **Then** they can add a new column, rename any column, pick a column accent color, toggle whether the column starts folded, reorder columns, and delete columns.
2. **Given** a member is editing a column, **When** they configure its rules, **Then** they can add one or more frontmatter `key: value` pairs, including setting a key's value to **Empty** (`null`, matching when the property is absent or blank and removing the property on move) and choosing **Current user** (`me`) for assignee rules.
3. **Given** two columns have overlapping rules, **When** a member reorders them in the column editor, **Then** board placement updates immediately using the new left-to-right first-match order.
4. **Given** a Kanban view has **Show "Maybe?" column** enabled, **When** a member toggles it off, **Then** the `Maybe?` catch-all column is hidden from the board without altering any underlying notes; toggling it back on restores the column with all unmatched board notes.
5. **Given** a Kanban view is saved with "Share with group" enabled, **When** another household member syncs, **Then** they see the same columns, colors, rules, folded defaults, and `Maybe?` setting, while dynamic `Current user` rules evaluate for whoever is viewing the board.

---

### User Story 4 - Search, Filter, Sort, and Sidebar Counters on Kanban Views (Priority: P2)

As a household member using a pinned Kanban view daily, I want inline search, board filters, sort order, sidebar matching-item counts, and unread indicators to work seamlessly with Kanban just like every other Saved View.

**Why this priority**: Keeping Kanban consistent with the rest of the Saved Views experience ensures users don't have to learn a separate filtering or navigation model.

**Independent Test**: Pin a Kanban view to the sidebar with the matching-item counter and unread indicator enabled. Verify the sidebar count matches the cards visible on the board. Type a search term into the view's inline search bar and verify cards filter across all columns (updating column counts live). Change **Sort** from Updated Date to Due Date and verify cards reorder inside every column. Have a collaborator edit a matching note and verify the sidebar unread indicator appears and clears after viewing.

**Acceptance Scenarios**:

1. **Given** a member opens a Kanban view and types in the inline search box or adjusts board filters, **When** results update, **Then** every column filters to matching cards and updates its card count badge immediately.
2. **Given** a member changes the view's **Sort** field or direction, **When** applied, **Then** cards within every column reorder to match the new sort setting.
3. **Given** a Kanban view is pinned in the sidebar with matching-item count or unread indicator enabled, **When** matching notes are added, moved, or edited by collaborators, **Then** the sidebar count and unread indicator stay accurate.

---

### Edge Cases

- **Moving a card into `Maybe?` (catch-all)**: Because `Maybe?` has no explicit `key: value` assignment of its own, it acts as a read-only catch-all for unmatched notes — dropping a card onto `Maybe?` is not permitted (and `Maybe?` is omitted from "Move to…" write targets), whereas explicit columns like `Not Now` (`status: not-now`) accept moves directly.
- **Move where an earlier column still matches**: Because moving only applies the target column's explicit keys, if a note still satisfies an earlier (left-hand) column after applying the target column's rules, first-match-wins keeps the card in that earlier column; the app surfaces a brief, plain-language notice explaining that the note was updated but still matches the earlier column so the move never looks silently broken.
- **Column with zero rules**: A user-created column must define at least one `key: value` rule before saving so it has unambiguous matching and move semantics (inline validation explains this in plain language).
- **Empty board or empty column**: An empty column remains visible (with count `0`) and accepts dropped cards so users can move items into it; a board with zero matching notes shows a clear empty state with quick actions to adjust filters or search.
- **Deleting all custom columns**: If a user deletes all explicit columns while `Maybe?` is off, the view displays a clear prompt to add a column or enable `Maybe?` rather than a blank screen.
- **Case-insensitive property keys and values**: Frontmatter property matching treats property keys case-insensitively (consistent with existing Spiti+ frontmatter handling) and writes canonical clean keys/values back to YAML frontmatter.
- **Collaborator edits and offline resilience**: Moving a card while offline updates the local Markdown note immediately and syncs on reconnect; if a collaborator modifies a note's frontmatter concurrently, normal household sync conflict preservation applies without losing note body content.
- **Accessibility and Dynamic Type**: All column headers, folded strips, card metadata, and "Move to…" actions work with VoiceOver (including full keyboard/VoiceOver card movement without drag-and-drop), Light/Dark appearances, and Accessibility text sizes without clipped text or broken layouts.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The app MUST add **Kanban** as a fifth selectable presentation in **View as** alongside **Notes**, **Todos**, **Calendar**, and **Contacts** across iPhone, iPad, and Mac.
- **FR-002**: A Kanban view MUST evaluate the Saved View's board filter and inline search against household **Markdown notes** (one note per card; inline checklist items are not standalone cards).
- **FR-003**: Each Kanban view MUST store an ordered list of explicit columns, where each column has a display name, an accent color, a default folded/expanded state, and one or more writable frontmatter matching rules (`key: value`, `key: empty/null`, or `assigned_to: me`).
- **FR-004**: When a Saved View is switched to **View as: Kanban** with no columns configured yet, the app MUST initialize Fizzy-style starter defaults: **Not Now** (`status: not-now`, folded), **Maybe?** catch-all enabled (expanded), and **Done** (`status: done`, folded).
- **FR-005**: Each Kanban view MUST provide a view-level toggle (**Show "Maybe?" column**) that controls whether board-matching notes not matched by any explicit column appear in a **Maybe?** catch-all column or are omitted from the board without modifying those notes.
- **FR-006**: Column placement MUST evaluate explicit columns left-to-right using **first match wins** (a note matches a column only if it satisfies all of that column's rules, where `empty/null` matches an absent or blank property value and `me` matches the current viewer). Every note MUST appear in at most one column.
- **FR-007**: Moving a card into an explicit target column MUST apply **only** the target column's explicit rules to the note's YAML frontmatter — setting each specified value (resolving `me` to the current viewer's identity), removing each `empty/null` key, and leaving all unmentioned frontmatter keys and the note body untouched.
- **FR-008**: Moving a card MUST be supported via drag-and-drop on Mac and iPad, and via an accessible "Move to…" action (context menu / card action) across iPhone, iPad, and Mac.
- **FR-009**: The **Maybe?** catch-all column MUST NOT accept card drops or appear as a "Move to…" write target because it defines no explicit frontmatter mutation.
- **FR-010**: Locked notes (`lock: true`) MUST NOT be mutated by Kanban moves; attempting to drag or move a locked card MUST leave the file unchanged and display a clear explanation.
- **FR-011**: If applying a target column's rules succeeds but the note still matches an earlier (left-hand) column under first-match-wins, the app MUST keep the note's updated frontmatter and display a concise, plain-language notice explaining why the card remained in the earlier column.
- **FR-012**: On Mac and iPad (regular width), folded columns MUST render as slim vertical strips showing the column's color accent, title, and matching card count; tapping a folded strip MUST expand it, and users MUST be able to fold an expanded column back.
- **FR-013**: On compact iPhone screens, columns MUST render as a full-width collapsible vertical layout showing each column's color accent, title, and card count, with cards displayed at full readable width without requiring cramped side-by-side horizontal scrolling.
- **FR-014**: Users MUST be able to add, rename, recolor, reorder, fold/unfold, edit rules for, and delete columns from the Kanban view's options menu, with validation preventing explicit columns with zero rules.
- **FR-015**: Cards within each column MUST be ordered according to the Saved View's **Sort** setting, and tapping any card MUST open its source note with Back returning cleanly to the Kanban view.
- **FR-016**: Household-shared Kanban views MUST sync their column definitions, colors, folded defaults, and `Maybe?` toggle across all household devices without breaking compatibility with existing Saved Views, while personal Kanban views MUST remain local to their creator.
- **FR-017**: Every frontmatter update triggered by a Kanban move MUST preserve human-readable, editable Markdown files and work offline with normal peer-sync convergence on reconnect.

### Key Entities

- **Kanban View Configuration**: Attached to a Saved View when `View as: Kanban` is used; holds the ordered list of **Kanban Columns** and the **Show "Maybe?" column** toggle.
- **Kanban Column**: A named stage on a board with an identifier, display title, accent color, default folded state, and one or more **Column Property Rules**.
- **Column Property Rule**: A single writable frontmatter criterion consisting of a property key (such as `status` or `assigned_to`) and a target state: a literal value, **Empty** (`null` / absent), or **Current user** (`me`, for assignee fields).
- **Kanban Card**: A visual projection of a matching household Markdown note showing its icon, title, short preview, due badge, assignee indicator, tags, and lock state.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A household member can switch any Saved View to Kanban and move a note between two stages in a single direct interaction (one drag on Mac/iPad or one "Move to…" selection on iPhone), reducing stage updates from 5+ manual note-editing steps to 1 action.
- **SC-002**: 100% of card moves leave the underlying Markdown note's body and unmentioned frontmatter properties completely unchanged while writing valid, human-readable YAML frontmatter for the target column's rules.
- **SC-003**: On Mac and iPad, folding `Not Now` and `Done` keeps active columns comfortably visible without horizontal scrolling for boards with 2–3 active stages, and expanding or folding any column responds immediately.
- **SC-004**: On compact iPhone (including Dark Mode and Accessibility text sizes), every column header, card title, metadata badge, and "Move to…" action remains legible and operable with zero clipped controls or horizontal overflow.
- **SC-005**: Household-shared Kanban views with `assigned_to: me` rules sync across member devices and accurately display each member's own assigned notes in that column without duplicating views.

## Assumptions

- **Single-stage card model**: In v1, cards represent Markdown notes only; inline checklist items (`- [ ]`) continue to be managed in **Todos** views.
- **No automatic background mutations**: Unlike 37signals' hosted Fizzy service, Spiti+ will not silently auto-close or auto-postpone stale notes in the background in v1, preserving explicit household control over note edits.
- **Within-column ordering**: Cards inside each column follow the Saved View's existing **Sort** setting (e.g., Updated Date, Due Date, Created Date, Name) rather than storing custom manual drag-ranking metadata in v1.
- **Inline card creation**: Creating new notes directly via an inline "+ Add card" button inside a column is deferred to a follow-up unless prioritized during planning; users create notes via existing Spiti+ flows and triage them on the board.
- **Platform scope**: Initial delivery targets the existing Spiti+ Apple app (iPhone, iPad, and Mac) with forward-compatible Saved View storage so sibling/future clients remain unaffected.
