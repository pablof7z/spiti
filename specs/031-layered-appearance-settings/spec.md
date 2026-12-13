# Feature Specification: Layered Appearance Settings

**Feature Branch**: `031-layered-appearance-settings`

**Created**: 2026-12-13

**Status**: Draft

**Input**: User description: "Layered app-level and path-level configuration with priority cascade (deeper wins, personal beats shared at same path; app-level personal equivalent to group `/`), starting with an Appearance tab in Settings for font family (including system default, serif, monospace, and installed fonts such as PT Mono), path-level shared vs. personal scope choice, explicit reset to default, and automatic pruning of redundant overrides."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Configure App-Level Appearance (Priority: P1)

A household member opens Settings, goes to the Appearance section/tab, and picks a preferred font family (such as System Default, Serif, Monospace, or a specific installed font like PT Mono on Mac). When left on System Default, no explicit app override is stored so group-shared defaults can apply; when set to an explicit font, notes across the app immediately render in that font unless a deeper path overrides it.

**Why this priority**: Establishes the settings entry point, font resolution pipeline, and personal baseline that all path-level overrides build upon.

**Independent Test**: Open Settings → Appearance, choose a font (e.g., Serif or PT Mono), dismiss Settings, and verify notes render in the chosen font in both read and edit modes; switch back to System Default and verify notes return to the system font (or the active group's shared root font if one exists).

**Acceptance Scenarios**:

1. **Given** no group or path overrides exist and app-level font is System Default, **When** a user opens any note, **Then** the note renders with the system default font.
2. **Given** app-level font is set to Serif and `group1` has a shared `/` setting of Monospace, **When** the user opens a note directly under `group1`'s `/`, **Then** the note renders in Serif because app-level personal overrides shared `/`.
3. **Given** app-level font is set to System Default (unset) and `group1` has a shared `/` setting of Monospace, **When** the user opens a note under `group1`, **Then** the note renders in Monospace.

---

### User Story 2 - Configure Shared & Personal Path-Level Appearance (Priority: P1)

A household member configures appearance for a group root or any folder/path (e.g., `/path1` or `/path1/path2`) and chooses whether the change applies to **everyone in the group** (shared) or **only for themselves** (personal). That setting automatically cascades to all descendant folders and notes unless a deeper path overrides it.

**Why this priority**: Core value of the feature—enabling different sections of a shared household workspace (e.g., code/logs in monospace, journals in serif, general notes in default) to have tailored appearance either for everyone or personally.

**Independent Test**: Set a shared font on `group1`'s `/` to Monospace and verify another member (or fresh sync) sees Monospace across descendants; set a shared override on `/path1` to System Default and verify `/path1/path2/path3/file.md` renders in System Default for everyone; set a personal override on `/path1/path2` to Serif and verify only this user sees Serif under `/path1/path2` while other members still see System Default.

**Acceptance Scenarios**:

1. **Given** `group1` has shared `/` font set to Monospace, **When** any member opens `/notes/a.md` or `/path1/path2/file.md`, **Then** the note renders in Monospace.
2. **Given** `group1` has shared `/` font set to Monospace and shared `/path1` font set to System Default, **When** any member opens `/path1/path2/path3/file.md`, **Then** the note renders in System Default.
3. **Given** `group1` has shared `/path1` font set to System Default and the user sets a personal override on `/path1/path2` to Serif, **When** the user opens `/path1/path2/file.md`, **Then** the user sees Serif while other group members still see System Default.
4. **Given** the user has a personal override on `/path1` set to Serif and `group1` has a shared setting on `/path1/path2` set to Monospace, **When** the user opens `/path1/path2/file.md`, **Then** the user sees Monospace because deeper paths always win over shallower paths.

---

### User Story 3 - Automatic Pruning of Redundant Overrides (Priority: P2)

When a user changes a path's appearance (shared or personal) back to the value that path would already inherit without an explicit override there, the system deletes the override instead of writing a redundant key.

**Why this priority**: Keeps shared group config files and local personal overrides clean, minimal, and predictable so changing a parent folder later continues to cascade cleanly to children that were reset.

**Independent Test**: With `/path1` resolving to Monospace and `/path1/path2` explicitly overridden to Serif, change `/path1/path2` to Monospace and verify that the `/path1/path2` font key (and empty config object/file if no other keys remain) is deleted rather than set to `"mono"`.

**Acceptance Scenarios**:

1. **Given** `/path1` resolves to Monospace and personal `/path1/path2` is set to Serif, **When** the user sets personal `/path1/path2` to Monospace, **Then** the personal `/path1/path2` font entry is removed rather than stored as Monospace.
2. **Given** shared `/path1` is Monospace and shared `/path1/path2` is Serif, **When** the user sets shared `/path1/path2` to Monospace, **Then** the shared `/path1/path2` font key is removed (and if no other settings remain in `/path1/path2`'s shared settings file, the file is cleaned up or left without the redundant key).
3. **Given** `/path1/path2` had its redundant override pruned while `/path1` was Monospace, **When** `/path1` is later changed to Serif, **Then** `/path1/path2` automatically inherits Serif.

---

### Edge Cases

- **Missing installed font on another device**: If a shared setting specifies a font name installed on Mac (e.g., `PT Mono`) that is unavailable on an iPhone, the app MUST fall back gracefully to the closest matching generic family or system default without crashing or overwriting the stored setting.
- **Hidden settings files in workspace UI**: Shared path settings files stored inside the synced workspace (e.g., `.settings.json`) MUST NOT appear as user notes in the sidebar tree, Quick Open, Search, Todos, Calendar, or Contacts, and MUST NOT corrupt unseen-change indicators.
- **Malformed or unknown keys in shared settings**: If a synced `.settings.json` contains unknown keys (from a newer version or future settings category) or invalid JSON, unknown keys MUST be preserved on unrelated edits and invalid JSON MUST fall back safely without crashing.
- **Offline edits & peer sync**: Shared path settings edited offline MUST persist locally and sync to group peers on reconnect using the existing peer sync mechanism; personal overrides MUST stay local to the device/app and never leak into synced group files.
- **Empty or removed folders / unlinked groups**: Unlinking a group cleans up or ignores orphaned personal path overrides for that group; deleting or renaming a folder handles associated settings cleanly.
- **Dynamic Type & Accessibility**: Font family changes MUST continue to scale with Dynamic Type and preserve semantic hierarchy (headings, body, code blocks, checklists, metadata).

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST provide a layered settings resolution engine supporting app-level personal settings and path-level settings (both shared per group and personal per group+path) that cascade to all descendant paths.
- **FR-002**: System MUST resolve any setting key for a path `/p1/p2/.../pk` in a group using strict precedence from highest to lowest:
  1. Personal override at `/p1/.../pk`
  2. Shared setting at `/p1/.../pk`
  3. (Repeating upward for each ancestor `/p1/.../p(k-1)` down to `/p1`, personal before shared at the same depth)
  4. Personal override at the group root `/`
  5. App-level personal setting (when explicitly set to a non-default value)
  6. Shared setting at the group root `/`
  7. Built-in system default
- **FR-003**: System MUST treat `default` at app level as "unset" (no explicit override, allowing group shared `/` to take effect) and `default` at path level as an explicit override to the system default font.
- **FR-004**: System MUST add an Appearance tab/section in Settings allowing the user to configure app-level font family (System Default, Serif, Monospace, or an installed custom font family available on the device, such as PT Mono).
- **FR-005**: System MUST allow configuring Appearance for a group root or any folder/path, with an explicit scope control letting the user choose whether the change applies to **Everyone in Group** (shared) or **Only for Me** (personal).
- **FR-006**: System MUST automatically prune redundant settings: when writing a value at a path (shared or personal) that equals the value that scope would already inherit without an explicit entry at that path, the system MUST remove the key instead of storing it.
- **FR-007**: Shared path settings MUST be stored in a synced workspace settings representation (e.g., per-directory `.settings.json` or equivalent synced file) that propagates to all group members without appearing in user-facing note lists, search, quick open, or widgets.
- **FR-008**: Personal app-level and personal path-level settings MUST be stored locally in the app and MUST NOT be written to shared group files.
- **FR-009**: Resolved font family MUST apply consistently across note reading mode (`MarkdownReadView`), editing mode (`SegmentedNoteEditor` / `SegmentedProseTextView`), and checklist items (`SegmentedChecklistSection`), while preserving Dynamic Type scaling and inline code monospace styling.
- **FR-010**: Unknown keys in shared settings files MUST be preserved when updating a known key so the settings architecture remains forward-compatible for future non-appearance settings.

### Key Entities

- **SettingScope**: Distinguishes `app` (global personal), `groupShared(groupId, path)`, and `groupPersonal(groupId, path)`.
- **AppearanceSettings**: Extensible settings namespace currently containing `font: FontSetting?` (supporting semantic presets `default`, `serif`, `mono`, and named font families like `"PT Mono"`).
- **LayeredSettingsDocument**: Generic JSON-backed container for settings at a path (extensible beyond `appearance`), preserving unknown fields on round-trip.
- **SettingsResolution**: Resolved effective value for a given `(groupId, path, key)` along with its provenance (which level/scope supplied it, and what the inherited value would be without the current path's explicit override).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Changing app-level or path-level font updates the rendered note font immediately (within one render frame / without reopening the note) in both read and edit modes.
- **SC-002**: 100% of precedence scenarios (app vs. shared `/`, deeper shared vs. shallower personal, explicit `default` reset, and personal vs. shared at same path) pass automated unit tests.
- **SC-003**: 100% of auto-pruning scenarios remove redundant keys (for both shared and personal scopes) and leave no stray overrides when a parent setting is subsequently changed.
- **SC-004**: Shared path settings sync between peers in the same group without appearing as notes in the sidebar, Quick Open, Search, Todos, Calendar, or Contacts.
- **SC-005**: `python3 apps/ios/scripts/check-ios-guardrails.py` passes with zero errors, and UI review confirms light/dark appearance and Accessibility Dynamic Type legibility.

## Assumptions

- Target platforms are iOS 26.0+ and Mac Catalyst (`project.yml`), where `UIFont.familyNames` exposes installed system/user fonts (including `PT Mono` on macOS).
- Shared `.settings.json` files live inside the synced workspace directory structure and leverage the existing peer sync engine (`NotesPeer`) rather than introducing a separate sync protocol.
- Path-level settings target directories (`/.settings.json`, `/trips/.settings.json`) and child page stems inside the containing directory's `.settings.json` (`children["athens"]` inside `/trips/.settings.json`), so configuring `/trips/athens.md` applies to both `/trips/athens.md` and `/trips/athens/*` (e.g., `/trips/athens/partenon.md`) without creating an empty `/trips/athens/` directory on disk.
- Appearance is the first settings category; the storage and resolution layer is designed generically so future categories (editor behavior, default sort, etc.) plug in without schema rewrites.
