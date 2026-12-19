# Feature Specification: Inline Notes View Widget

**Feature Branch**: `057-inline-notes-view`

**Created**: 2026-12-19

**Status**: Draft

**Input**: Embed a criteria-based list of note links anywhere in a note using View as Notes. DigDig `55245/transcript^0` and planning request `55245/transcript^30`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Embed a Live Criteria-Based Note Link List in Any Note (Priority: P1)

A household member writing a hub note, project overview, or daily log embeds an inline Notes View block (either extending an existing Notes View or defining inline filter criteria such as folder path, tags, or frontmatter properties). Inside the note, the block renders a live, bounded list of matching note links with each note's icon, title, subtitle/metadata, and unread or status cues. Tapping any row opens that note directly; when more notes match than the configured limit, an inline "Show N more" control expands the remaining matches without leaving the note, and "Full View" opens the complete View.

**Why this priority**: This is the core user request — replacing manually maintained link lists with live, criteria-driven note link lists embedded anywhere in a note.

**Independent Test**: Open a note containing an inline `spiti-view` block with `viewAs: "notes"` (both standalone filter and `extends` an existing Notes View). Verify matching notes render as clickable links in the configured sort order, respect the item limit with an inline expand/collapse control, open the target note on tap, and open the full View from the card header.

**Acceptance Scenarios**:

1. **Given** a note containing an inline View block with `viewAs: "notes"` and a filter rule (for example, notes under `projects/kitchen` with `status: in-progress`), **When** the member opens the note, **Then** the block displays a header with the View's title, icon, and total matching note count, followed by a live list of matching note links in the configured sort order.
2. **Given** an inline Notes View block that extends an existing Notes View and adds an extra filter rule or sort override, **When** the member opens the note, **Then** the block merges the base View's criteria with the inline overrides and displays only notes matching the combined criteria.
3. **Given** an inline Notes View matching 12 notes with `limit: 5`, **When** the member views the note, **Then** 5 note links are shown with a "Show 7 more" control; tapping it reveals all 12 links and switches to "Show less".
4. **Given** an inline Notes View displaying matching note links, **When** the member taps a note link, **Then** that note opens directly (and on Mac, secondary-click offers the standard open in split, tab, or new window actions, and the row’s context menu offers Archive when permitted).
5. **Given** an inline Notes View with `notesLayout: "cards"`, **When** the member opens the note, **Then** the bounded matching notes render in the compact card grid layout inside the inline card, and switching layout from the block's options menu persists the change to the note's Markdown.

---

### User Story 2 - Insert and Configure an Inline View From the Note Editor (Priority: P2)

A household member editing any regular note can insert a new inline View (Notes or Todos) at the current cursor position from the note's overflow menu or the Command Palette without hand-writing JSON. The configuration sheet lets them pick an existing Notes or Todo View to extend, or create a custom Notes or Todo query, set a custom title, scope to the current note's folder, configure filter rules, choose layout (`List` or `Cards` for Notes; `Nested`, `Grouped`, or `List` for Todos), pick a sort order, and set the visible item limit while seeing a live matching count.

**Why this priority**: Hand-typing JSON fenced blocks is error-prone; a first-class insert and edit flow makes inline note lists immediately usable on both iPhone and Mac.

**Independent Test**: Place the cursor in the middle of a note, trigger "Insert Inline View" from the note menu or Command Palette, choose a Notes View or custom Notes query with a filter rule and limit, confirm, and verify the live inline Notes View appears at the cursor position and can be edited or removed later.

**Acceptance Scenarios**:

1. **Given** a member is editing a regular note (not a contact or standalone View note) with the cursor between two paragraphs, **When** they invoke "Insert Inline View" from the note's overflow menu or the Command Palette and save the configuration, **Then** the new inline View block is inserted at the cursor position between the two paragraphs without losing surrounding text.
2. **Given** the inline View editor sheet is open for inserting or editing a block, **When** the member opens the View source picker, **Then** they can choose "Custom Notes Query", "Custom Todo Query", or any existing single-level Notes or Todo View in the workspace.
3. **Given** the member selects a Notes source (existing Notes View or Custom Notes Query) in the editor sheet, **Then** the sheet displays Notes-appropriate controls: layout (`List` / `Cards`), standard and custom-property sort options, visible item limit, optional "Only in <current folder>" toggle, Filter Rules builder, and a live "Matching notes" count.
4. **Given** an existing inline Notes View block in a note, **When** the member opens its options menu (`...`) and taps "Edit View…", **Then** the editor sheet opens prefilled with the block's current source, filters, layout, sort, and limit, and saving updates the block in place.
5. **Given** an existing inline Notes View block in a note, **When** the member switches its layout (`List` vs `Cards`) or removes the block from its options menu, **Then** the note's Markdown updates cleanly and preserves all untouched content.

---

### User Story 3 - Live Workspace Updates, Empty States, and Safe Fallbacks (Priority: P3)

When notes in the workspace are created, edited, renamed, moved, tagged, or archived (locally, via peer sync, or by an agent), every visible inline Notes View refreshes automatically without reopening the host note. Empty results, missing base Views, nested extensions, and unsupported View presentations (Calendar, Kanban) each display clear, non-destructive states.

**Why this priority**: A live query widget loses trust if it shows stale results or breaks when underlying notes or base Views change.

**Independent Test**: With an inline Notes View open on screen, edit a matching note's frontmatter property or archive it, and verify the inline list and count update automatically. Also test a query matching 0 notes, a missing `extends` target, and a Calendar/Kanban inline View block.

**Acceptance Scenarios**:

1. **Given** an inline Notes View filtering by `status: in-progress`, **When** a matching note's `status` changes to `done` or a new note with `status: in-progress` is created, **Then** the inline list and header count update automatically to reflect the change.
2. **Given** an inline Notes View whose filter matches zero notes, **When** the member views the note, **Then** the block displays a compact inline empty state inside the card with its header and `Full View` / `Edit View…` actions still accessible.
3. **Given** an inline View block whose `viewAs` resolves to `calendar` or `kanban`, **When** the member views the note, **Then** the block displays the fallback message indicating inline preview supports Notes and Todo views and invites them to open `Full View`.
4. **Given** an inline View block with malformed JSON or an `extends` path pointing to a deleted or chained View, **When** the member views the note, **Then** the raw Markdown is preserved without data loss and a clear recovery state is shown.

---

### Edge Cases

- **Host note matches its own filter**: When a hub note sits inside the folder or matches the criteria of its own inline Notes View, should it appear in its own list? Yes by default (consistent with standalone Views so the count matches `Full View`), and tapping it is a harmless no-op or focuses the current note without crashing or creating infinite recursion (inline Notes Views render links/cards, never nested note bodies).
- **Read-only note presentation**: When the host editor is in read-only mode, the inline Notes View still renders live results, allows opening linked notes, expanding `Show N more`, and opening `Full View`, while hiding destructive/edit controls (`Edit View…`, `Layout`, `Remove View`).
- **Archived notes**: Respects the View's `archived` setting (`exclude`, `include`, `only`) identically to standalone Views; archived notes included by an explicit `archived: "include"` or `archived: "only"` View MUST remain visible in the inline list rather than being silently filtered out by link-list defaults.
- **Dynamic Type and narrow widths**: At Accessibility Dynamic Type sizes and on compact iPhone widths, the header title, count badge, `Full View` action, and note rows wrap cleanly without clipping or overlapping controls.
- **Unmodified Markdown preservation**: Editing prose elsewhere in the host note MUST preserve untouched inline `spiti-view` blocks byte-for-byte.
- **Multiple inline Views in one note**: A single note may embed multiple inline Notes and/or Todo Views (for example, "In Progress" and "Needs Decision" sections on a project hub); each block maintains independent expand/collapse state and stable row identities.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Inline `spiti-view` blocks resolving to `viewAs: "notes"` MUST render live matching notes inside the note editor rather than showing the unsupported-presentation fallback.
- **FR-002**: Inline Notes Views MUST evaluate criteria (`extends`, `where` filters, `archived`, `sort`) using the exact same View evaluation rules as standalone Views, so the matching rows, their order, and the total matching count agree with `Full View`. The inline widget shows current matches. A full View can still display dimmed rows it has retained outside the filter.
- **FR-003**: Inline Notes Views MUST render the `list` layout (default) using the app's native link-list row presentation (read-only: no inline add/reorder/delete list mutations) so icons, subtitles, status badges, archive actions, and open-link behaviors (including Mac split/tab/new-window context actions) match standalone View as Notes.
- **FR-004**: Inline Notes Views MUST render the `cards` layout when `notesLayout` resolves to `cards`, displaying the bounded matching notes in the native card grid.
- **FR-005**: Inline Notes Views MUST respect the configured `limit` (clamped to the existing inline view bounds) with an inline `Show N more` / `Show less` toggle when total matching notes exceed `limit`.
- **FR-006**: Inline Notes Views MUST update automatically when workspace notes, frontmatter metadata, archive state, or referenced base View definitions change.
- **FR-007**: The note editor MUST expose an "Insert Inline View" action in the note overflow menu (`...`) and the Command Palette for editable regular notes (not contacts or standalone View notes), inserting the new `spiti-view` block at the current cursor position with undo support.
- **FR-008**: The inline View editor sheet MUST support both Notes and Todo Views: choosing an existing single-level Notes or Todo View as a base, or creating a Custom Notes Query or Custom Todo Query, with presentation-appropriate layout, sort, limit, folder-scope, and filter controls plus a live matching count.
- **FR-009**: The inline View block header and options menu MUST adapt cleanly to Notes Views (showing the matching note count, `Full View`, `Edit View…`, `Layout` (`List` / `Cards`), and `Remove View` when editable) and hide edit controls when the host note is read-only.
- **FR-010**: Unsupported inline View presentations (`calendar`, `kanban`) MUST continue to render a clear fallback message stating that inline preview supports Notes and Todo views and offering `Full View`.
- **FR-011**: The underlying note Markdown MUST remain plain, human-readable `spiti-view` JSON fenced blocks using the existing canonical View block schema, with zero new storage formats or schema migrations.

### Key Entities

- **Inline View Block**: A fenced `spiti-view` block embedded inside a Markdown note, specifying either a standalone query (`viewAs`, `where`, `sort`, `archived`, layout, `title`, `limit`) or an `extends` reference to a View plus optional overrides.
- **Inline Notes Slice**: The bounded subset of evaluated matching note summaries displayed inline (`displayed` entries up to `limit`, `totalCount`, `remainingCount`), controlled by the block's local expanded state.
- **Inline View Editor Configuration**: The user's structured editing state for inserting or modifying an inline View block (source View or custom Notes/Todo query, title override, presentation-specific layout, sort specification, limit, archive mode, and filter rules).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A member can insert a criteria-based inline Notes View into any note via the overflow menu or Command Palette and see live matching note links in under 20 seconds without typing raw JSON.
- **SC-002**: 100% of matching rows and their order agree between the inline Notes View and `Full View` for the same resolved View definition (with inline display bounded by `limit` until expanded).
- **SC-003**: Editing, creating, or archiving a note that affects an inline Notes View's filter updates the visible inline list and count automatically with no manual refresh or note reopen.
- **SC-004**: Existing inline Todo Views, `kanban-column` embeds, and untouched Markdown around inline blocks exhibit zero regressions in round-trip serialization, rendering, or editing.

## Assumptions

- **Platform scope**: This spec and plan cover the iOS / iPadOS / Mac Catalyst app (`apps/ios/Spiti`). Android inline `spiti-view` rendering is tracked separately in `apps/android/parity-state.json` (`inlined-spiti-view-blocks`) and will pick up both Notes and Todo inline rendering in its Android parity wave.
- **Default for new inline inserts**: When inserting a new inline View from the editor, the sheet supports both Notes and Todo sources (defaulting to a Notes source or letting the user pick between existing Views and Custom Notes / Custom Todo queries cleanly in one step).
- **No recursive inline embedding**: Inline Notes Views render clickable note links or preview cards, never embedded note bodies, so self-matching host notes cannot recurse.
- **No new backend or sync format**: `ViewDocument.BlockPayload` already serializes `viewAs: "notes"`, `notesLayout`, `sort`, `where`, `archived`, `extends`, and `limit` identically for standalone Views and inline blocks.
