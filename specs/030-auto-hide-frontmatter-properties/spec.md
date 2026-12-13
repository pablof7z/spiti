# Feature Specification: Group Auto-Hidden Frontmatter Properties

**Feature Branch**: `030-auto-hide-frontmatter-properties`  
**Created**: 2026-12-13  
**Status**: Draft  
**Input**: Store a group-wide list of frontmatter keys in `.household.json` that are hidden by default in the collapsed note properties preview (while remaining visible when the properties editor is open), defaulting to `short-description` and `description`, and configurable via `Settings > Groups > [Group] > Properties > Auto-hide [+/-]`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Clean Note Preview with Default Auto-Hidden Keys (Priority: P1)

A household member opens a note whose YAML frontmatter includes `short-description` and/or `description` (for example, `Pod0` with `short-description` and `description` metadata). In the default collapsed preview under the `# Title`, those keys are omitted so long descriptive metadata does not clutter the top of the page. When the member opens the Properties editor while editing the note, those properties appear normally and can be viewed, edited, or removed.

**Why this priority**: Directly removes visual clutter on notes with descriptive frontmatter across every device in the household with zero manual setup.

**Independent Test**: Open a note containing `short-description`, `description`, and `status: active` in read mode and collapsed edit mode; verify the summary bar displays only `status: active` (and hides completely if all frontmatter keys on the note are auto-hidden). Focus the title while editing to open the Properties panel and verify `short-description` and `description` are visible and editable.

**Acceptance Scenarios**:

1. **Given** a newly created or existing household group with default auto-hide settings (`["short-description", "description"]`), **When** a member views a note containing `short-description`, `description`, and `due: 2026-12-20`, **Then** the collapsed properties preview shows `Due: ...` and omits `short-description` and `description`.
2. **Given** a note whose only frontmatter keys are `short-description` and `description`, **When** the note is opened in reading mode or collapsed editing mode, **Then** no properties summary bar is rendered below the title.
3. **Given** the same note in editing mode, **When** the member opens the Properties editor (e.g. by focusing the title or tapping the summary bar), **Then** `short-description` and `description` are displayed in the Properties editor and can be edited or removed.
4. **Given** frontmatter keys with different casing (e.g., `Short-Description` or `DESCRIPTION`), **When** the collapsed preview is rendered, **Then** matching is case-insensitive and those keys are hidden.

---

### User Story 2 - Configure Auto-Hidden Keys in Group Settings (Priority: P1)

A household member opens `Settings`, taps the active group under `Groups`, opens `Properties`, and adds or removes frontmatter keys in the `Auto-hide` list using `+` / `-` controls. The change saves to the group's `.household.json` CRDT room, updates note previews immediately on this device, and syncs to all other enrolled peers in the group.

**Why this priority**: Lets each household tailor which metadata keys stay out of the note preview without editing JSON files manually.

**Independent Test**: In `Settings > Groups > [Active Group] > Properties`, add a custom key (e.g. `aliases`), verify it persists and hides `aliases` in note previews, then remove `description` and verify `description` reappears in note previews.

**Acceptance Scenarios**:

1. **Given** an enrolled device in an active group, **When** the member navigates to `Settings > Groups > [Active Group] > Properties`, **Then** the `Auto-hide` section lists `short-description` and `description` by default.
2. **Given** the `Properties` settings screen, **When** the member enters a key (e.g. `aliases`) and taps `+` (or submits), **Then** the key is appended to `Auto-hide`, saved to `.household.json`, and immediately hidden from collapsed note previews.
3. **Given** the `Properties` settings screen, **When** the member removes a key via `-` (or swipe-to-delete), **Then** the key is removed from `Auto-hide`, saved to `.household.json`, and immediately visible again in collapsed note previews.
4. **Given** a member removes all keys from `Auto-hide`, **When** the group reloads or syncs, **Then** the empty list `[]` is preserved (it does not revert to the defaults).

---

### User Story 3 - Sync and `.household.json` Projection Compatibility (Priority: P2)

`notes-kind2` projects `auto_hide_properties` in `.household.json` and reconciles edits cleanly, while existing groups created before this feature seamlessly inherit the default list `["short-description", "description"]` without migration failures or sync rejections.

**Why this priority**: Preserves backward compatibility with existing groups, older `.household.json` files on `notes-kind2`, and peer-to-peer CRDT sync.

**Independent Test**: Load a pre-existing `CheckpointStore` / `.household.json` without `auto_hide_properties`, verify `People::load` returns `["short-description", "description"]`, verify `reconcile_people()` updates `.household.json` cleanly, and verify two peers sync updates to `auto_hide_properties` over `PEOPLE_ROOM`.

**Acceptance Scenarios**:

1. **Given** an existing `PEOPLE_ROOM` Loro document or `.household.json` on disk without `auto_hide_properties`, **When** loaded by `notes-peer`, **Then** it resolves to `["short-description", "description"]` without error.
2. **Given** two peers in the same group, **When** Peer A updates `auto_hide_properties` in Settings, **Then** Peer B receives the updated list via `PEOPLE_ROOM` sync and updates its collapsed note previews.
3. **Given** an unapproved or unlinked peer, **When** it attempts to modify `auto_hide_properties`, **Then** the write is rejected with `ApprovalRequired`.

### Edge Cases

- **Empty or whitespace-only key**: Ignored / rejected with validation feedback; cannot be added to `Auto-hide`.
- **Duplicate key with different casing** (e.g., adding `Description` when `description` is already listed): Deduplicated case-insensitively without creating duplicate rows.
- **Overlong key (>120 UTF-8 bytes) or control characters**: Rejected consistently by both Swift UI validation and Rust `group::label`.
- **Locked notes (`lock: true`)**: `Locked by: <member>` remains visible in the summary bar as a lock-state indicator even if other properties are hidden.
- **Contacts (`type: contact`)**: Contacts open with the Properties editor expanded by default, so all properties (including auto-hidden keys) remain visible in the open editor; if collapsed, auto-hide applies to the summary bar.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `notes-peer` MUST store `auto_hide_properties: Vec<String>` in the group's `PEOPLE_ROOM` (`.household.json`) Loro document under the `group` map and project it in `PeopleFile` as `"auto_hide_properties"`.
- **FR-002**: New groups created via `group::create` MUST initialize `auto_hide_properties` to `["short-description", "description"]`.
- **FR-003**: Existing groups and legacy `.household.json` files that omit `auto_hide_properties` MUST default to `["short-description", "description"]` on read, while an explicitly saved empty list `[]` MUST remain empty.
- **FR-004**: `notes-peer` MUST validate and normalize `auto_hide_properties` (trim whitespace, validate with `label()`, deduplicate case-insensitively preserving order) and restrict updates to enrolled group peers.
- **FR-005**: `notes-peer` UniFFI (`LocalNotes`) MUST expose `auto_hide_properties() -> Result<Vec<String>, WorkspaceError>` and `set_auto_hide_properties(keys: Vec<String>) -> Result<(), WorkspaceError>`.
- **FR-006**: `NotePropertiesView.summaryItems(for:roster:autoHiddenKeys:)` MUST exclude any frontmatter property whose key matches an entry in `autoHiddenKeys` case-insensitively, while always preserving `Locked by` when the note is locked.
- **FR-007**: `InlinePropertiesPanel` (the expanded properties editor) MUST always display all frontmatter properties regardless of `autoHiddenKeys`.
- **FR-008**: `GroupSettingsView` (under `Settings > Groups > [Active Group]`) MUST provide a `Properties` navigation row leading to `GroupPropertiesSettingsView`, which displays an `Auto-hide` section with `+` (add key) and `-` (remove key) controls that persist through `WorkspaceSyncCoordinator` to `.household.json` and trigger sync.

### Key Entities

- **Group Auto-Hide Properties (`auto_hide_properties`)**: Ordered, case-insensitively deduplicated list of frontmatter key names stored in `PEOPLE_ROOM` (`.household.json`), defaulting to `["short-description", "description"]`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Notes with `short-description` and `description` frontmatter render without those keys in the collapsed preview bar on both iOS and Mac Catalyst, while still showing them in the open Properties editor.
- **SC-002**: Adding or removing keys in `Settings > Groups > [Active Group] > Properties > Auto-hide` persists across reloads, updates `.household.json`, and syncs between enrolled peers.
- **SC-003**: Existing Rust (`cargo test -p notes-peer`), backend (`cargo test -p notes-backend`), iOS guardrail (`check-ios-guardrails.py`), and iOS unit tests pass with new coverage for defaults, empty-list persistence, case-insensitive filtering, and sync.
