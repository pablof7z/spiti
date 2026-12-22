# Feature Specification: Omnibar-First Hotkeys & Unified Editor Settings (`060-omnibar-first-hotkeys`)

**Feature Branch**: `feat/remove-hotkeys-settings`
**Created**: 2026-12-22
**Status**: Draft

## User Scenarios & Testing

### User Story 1 - Unified Editor Settings Without Hotkeys Tab (Priority: P1)

A Spiti+ user opens Settings on Mac, iPad, or iPhone. Instead of separate `Appearance`, `Editor`, and `Hotkeys` destinations, they see a single `Editor` destination containing typography/appearance settings (fonts, font size, preview, path overrides) plus Mac-only `Toolbar` placement and `Navigation Modifiers` pickers. `Settings > Hotkeys` no longer exists.

**Acceptance Scenarios**:

1. **Given** the user opens Settings on Mac, iPad, or iPhone, **When** they inspect top-level destinations, **Then** there is a single `Editor` destination and no `Appearance` or `Hotkeys` destinations.
2. **Given** the user opens `Settings > Editor` on Mac, **When** the view renders, **Then** it displays Body Font, Heading Font, Font Size, Preview, Path Overrides (when present), `Toolbar` placement picker, and `Navigation Modifiers` pickers (with a `Reset Navigation Modifiers` button when customized).
3. **Given** the user opens `Settings > Editor` on iPhone or iPad, **When** the view renders, **Then** it displays the typography/appearance controls and omits Mac-only Toolbar and Navigation Modifiers sections.

### User Story 2 - Automatic Keybinding Release on Delete, Archive, and Move (Priority: P1)

A user binds a custom hotkey to a note, folder, view, or layout. When that target is deleted or archived, its keybinding is automatically released so the shortcut is immediately available again and no orphaned binding remains. When a note or folder is moved or renamed, its keybinding follows the new path. Switching to a different workspace/group does not wipe bindings belonging to other groups.

**Acceptance Scenarios**:

1. **Given** a note or view has a custom hotkey bound to its path (or a path-scoped command/quick-action/template anchored at that path), **When** the user deletes or archives that note/view, **Then** the binding is automatically removed from the keymap and the key combination can be bound elsewhere without conflict.
2. **Given** a note or folder has a custom hotkey bound to its path, **When** the user moves or renames it to a new path, **Then** the binding is re-keyed to the new path and continues opening the moved item.
3. **Given** a user has a custom hotkey bound to `/projects/spiti/inbox` in Personal, **When** they switch to Household, **Then** the Personal binding is preserved untouched.

### User Story 3 - Reset All Hotkeys via Omnibar (Priority: P2)

A user who wants to restore all customized keyboard shortcuts and navigation modifiers to defaults opens the omnibar, searches for `Reset All Hotkeys`, selects it, confirms the destructive alert, and all customizations are cleared.

**Acceptance Scenarios**:

1. **Given** the user has customized one or more shortcuts or navigation modifiers, **When** they invoke `Reset All Hotkeys` from the omnibar and confirm, **Then** all custom overrides and navigation modifier changes are reset to defaults.
2. **Given** the user invokes `Reset All Hotkeys` from the omnibar, **When** they tap Cancel in the confirmation alert, **Then** all existing customizations remain unchanged.

### User Story 4 - Manage Saved Launcher Commands in the Omnibar (Priority: P2)

A user who created a Saved Launcher Command (`LauncherPreset`) can rename or delete it directly from its row context menu in the omnibar without needing a separate Settings screen.

**Acceptance Scenarios**:

1. **Given** a Saved Launcher Command appears in the omnibar, **When** the user opens its context menu and chooses `Rename Command…`, **Then** a native rename alert updates the preset title (and its bound shortcut metadata).
2. **Given** a Saved Launcher Command appears in the omnibar, **When** the user opens its context menu and chooses `Delete Command`, **Then** the preset and any shortcut bound to it are atomically removed.

### Edge Cases

- Archiving or deleting a folder with child notes that have path-bound shortcuts: all descendant path bindings are released along with the folder's own binding.
- Moving a folder with nested bound notes: all moved descendant paths are re-keyed according to the move mapping.
- Deleting a layout from any entry point releases its `switchLayout` shortcut override.
- Invoking `Reset All Hotkeys` when no customizations exist still confirms cleanly and is a safe no-op.

## Requirements

### Functional Requirements

- **FR-001**: Remove `Settings > Hotkeys` (`HotkeysSettingsView` and its `SettingsDestination` case) from Settings on all platforms.
- **FR-002**: Merge `Appearance` (`AppearanceSettingsView`) and `Editor` (`EditorSettingsView`) and Mac `Navigation Modifiers` into a single `Settings > Editor` screen using native SwiftUI `List` (`.insetGrouped`) and native `Picker` controls, with zero explanatory footer paragraphs.
- **FR-003**: Automatically release path-bound keymap overrides (`.path`, `.scopedCommand`, `.quickAction`, `.template`) when notes, folders, or views are deleted or archived, and release layout overrides when a layout is deleted.
- **FR-004**: Automatically re-key path-bound keymap overrides (and matching preset `scopePath` values) when notes or folders are moved/renamed.
- **FR-005**: Preserve bindings belonging to other groups when switching workspaces/groups.
- **FR-006**: Expose `Reset All Hotkeys` as a global omnibar command guarded by a native confirmation alert.
- **FR-007**: Expose `Rename Command…` and `Delete Command` context-menu actions on Saved Launcher Command rows in the omnibar.

### Key Entities

- **KeymapStore**: Owns shortcut overrides, navigation modifiers, and saved launcher presets; gains path-pruning and path-rekeying lifecycle operations.
- **EditorSettingsView**: Unified Settings destination combining appearance typography/overrides with Mac toolbar placement and navigation modifiers.

## Success Criteria

### Measurable Outcomes

- **SC-001**: Settings top-level navigation contains a single `Editor` destination and zero `Hotkeys` or standalone `Appearance` destinations.
- **SC-002**: Deleting or archiving any note, folder, view, or layout releases its custom hotkey immediately with zero orphaned conflicts.
- **SC-003**: Moving or renaming a note or folder preserves its custom hotkey on the new path.
- **SC-004**: `Reset All Hotkeys` and Saved Launcher Command rename/delete work end-to-end from the omnibar without any Settings Hotkeys screen.
- **SC-005**: All iOS guardrails, unit tests, and native UI hierarchy checks pass cleanly.
