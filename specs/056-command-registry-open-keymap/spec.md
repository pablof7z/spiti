# Feature Specification: Command Registry, Open Keymap & Parameterized Launcher Meta-Commands

**Feature Branch**: `056-command-registry-open-keymap`
**Created**: 2026-12-18
**Status**: Approved Architecture (`VERDICT: PASS` on v4)
**Input**: Focal note `projects/spiti/work/command-registry-and-open-keymap` and verified `architecture` subpage.

## User Scenarios & Testing

### User Story 1 — Record a Hotkey for Any Item Directly From the Command Palette (Priority: P1)
As a Spiti+ user on Mac Catalyst or iPadOS (with a hardware keyboard), I open the Command Palette (`⌘P`), highlight any item — a note, folder, global command, contextual active-note command, scoped command, path-scoped quick action, plugin command, or saved launcher meta-command — press the Record Hotkey shortcut (`⌘⇧K` by default), type my desired key combination, and immediately bind that shortcut without leaving the palette.

**Acceptance Scenarios**:
1. **Given** the Launcher is open with any bindable item highlighted (note, folder, command, scoped command, quick action, plugin command, or saved preset), **When** the user presses `⌘⇧K`, **Then** the highlighted row enters inline capture mode (`Type shortcut… · ⌫ clear · Esc cancel`), app menu shortcuts are suspended, and the next valid chord is captured.
2. **Given** inline capture mode is active, **When** the user presses `Esc`, **Then** capture cancels and focus returns to the Launcher search field without dismissing the Launcher.
3. **Given** inline capture mode is active, **When** the user presses `⌫` (Delete) with no modifiers, **Then** any existing shortcut on that item is cleared and focus returns to the Launcher search field.
4. **Given** the user captures a chord already bound to another target in the same scope, **When** the conflict prompt appears inline, **Then** the user can choose **Replace** (re-assigning the chord and unbinding the previous owner) or **Cancel**, and focus returns to the Launcher search field.
5. **Given** a shortcut is recorded for a note, folder, scoped quick action, plugin command, or saved preset, **When** the user dismisses the Launcher and presses that shortcut anywhere in the active workspace window (including while editing prose in `UITextView`), **Then** the bound target executes immediately.

### User Story 2 — Create and Trigger Pre-Filled Launcher Meta-Commands (Priority: P1)
As a Spiti+ user, I can save a pre-filled Launcher configuration (active tab, scope path, and query text — e.g., 4th tab `Paths`, scoped to `Projects > Spiti+`, with `"hello"` in the search field) as a named meta-command, run it from the palette, or bind a hotkey to it so one keystroke opens the palette already in that exact state.

**Acceptance Scenarios**:
1. **Given** the Launcher is open on Tab 4 (`Paths`), scoped to `/projects/spiti`, with `"hello"` typed in the input field, **When** the user runs `"Save Current Launcher View as Command…"` and confirms a name, **Then** a saved `LauncherPreset` is persisted and immediately appears in the Launcher as a runnable, pinnable, hotkey-bindable command.
2. **Given** a saved `LauncherPreset` is bound to a hotkey (e.g., `⌘⌥S`), **When** the user presses `⌘⌥S` while the Launcher is closed, **Then** the Launcher opens on Tab 4 (`Paths`), scoped to `Projects > Spiti+`, with `"hello"` pre-filled and the cursor at the end (`querySelection = .end`).
3. **Given** the Launcher is already open in another tab or scope, **When** the user triggers a `LauncherPreset` hotkey, **Then** the open Launcher mutates in-place to the preset's tab, scope, and query rather than closing or failing to open a second modal.
4. **Given** a plugin command (e.g. `Mosaico: Mount Mosaico View`) is invoked without a target path and returns `PluginCommandOutcome.promptLauncher(...)`, **Then** the Launcher opens/mutates in-place with the suggested scope, pre-selected query (`selectQuery = true` → `.selectAll`), and a locked `LauncherCommandPrompt` so pressing `Return` executes that plugin command with the typed path instead of `"Create note"`.

### User Story 3 — Inspect, Edit, and Clean Up Custom Shortcuts & Presets in Settings (Priority: P2)
As a Spiti+ user, I can open Settings → Hotkeys (including in Mac Catalyst's separate Settings window) to search all built-in shortcuts, custom palette bindings, and saved launcher presets, re-record or clear bindings, edit/delete presets, and spot + remove stale targets whose underlying path or quick action no longer exists.

**Acceptance Scenarios**:
1. **Given** the user has recorded custom shortcuts for notes, quick actions, and launcher presets, **When** they open Settings → Hotkeys, **Then** a **Custom Shortcuts** section lists each target with its live title (falling back to `lastKnownTitle` if no workspace window is open), shortcut badge, and stale indicator if missing.
2. **Given** the user deletes a saved `LauncherPreset` in Settings, **Then** both the preset and any hotkey override bound to it are atomically removed.
3. **Given** a bound note path is deleted or archived, **When** the user triggers its hotkey, **Then** a brief non-blocking toast reports that the target was not found instead of silently doing nothing.

## Functional Requirements

- **FR-001 (Unified Target Identity):** Replace `HotkeyAction` (as keymap key) and `LauncherItemKey` (for pins, history, and hotkeys) with one `CommandTarget` enum keyed by `CanonicalLogicalPath` (trimmed, leading `/`, lowercased, custom single-value `Codable`, never stripping `.md`) and open command IDs (`CommandID` constants + dynamic/plugin commands).
- **FR-002 (Split Preset vs. Presentation State):** Persist `LauncherPresetSpec(tab, scopePath, query)` inside `LauncherPreset`, and bind ephemeral `LauncherPresentationState(spec, querySelection, selectionToken, commandPrompt)` from `WorkspaceViews` into `LauncherView` (deleting `LauncherView`'s duplicate private `@State`).
- **FR-003 (SpitiPluginKit Prompt Contract):** Expose `PluginLauncherPrompt` and `PluginCommandOutcome` (`.handled` | `.promptLauncher`) in `SpitiPluginKit` and preserve `(pluginID, command)` in `SpitiPluginHost.launcherCommands()`.
- **FR-004 (Open Keymap & Single Reserved-Key Table):** Replace `HotkeysStore` with `KeymapStore` atomically owning `overrides: [CommandTarget: HotkeyOverride]` and `presets: [LauncherPreset]`. Define one `LauncherReservedKeys(isMac:)` table consumed by `KeyCommandTextField.keyCommands`, `KeymapStore.conflictingTarget`, and `KeymapStore.activeBinding(for:isLauncherOpen:)` (suppressing global shortcuts against `LauncherReservedKeys ∪ activeBindings(in: .launcher)` while the launcher is open).
- **FR-005 (Platform-Agnostic Router & Menu Delivery):** Replace `WorkspaceCommandActions`, `FocusedWorkspaceCommands`, `MacWorkspaceCommandRouter`, and `.spitiCreateNewNote` with platform-agnostic `WorkspaceCommandRouter` (`dispatch(_:input:)`, `Equatable` `CommandMenuCapabilities`, `AppCommandHandler` fallback, `activeCatalog`). Expose dynamic user bindings in `SpitiCommands` via `CommandMenu("Shortcuts") { ForEach(...) }` and rebuild `UIMenuSystem.main` on both Mac Catalyst and iPadOS.
- **FR-006 (Shared In-Place Key Capture):** Extract `HotkeyCaptureView`, `HotkeyCaptureResult`, and `HotkeyConflictPrompt` into `HotkeyCapture.swift` shared by `HotkeysSettingsView` and `LauncherView`, with reliable focus restoration and `Esc` handling inside `FloatingPaletteOverlay`.
- **FR-007 (Locked Product Decisions):** Path/folder/quick-action hotkeys resolve in whichever workspace window is currently active. Saved launcher presets default to `querySelection = .end` (cursor at end); plugin mount prompts explicitly pass `.selectAll`.
- **FR-008 (Zero Legacy Shims & Guardrails):** Use clean `v2` storage keys (`spiti.keymap.v2`, `spiti.launcherPins.v2.<namespace>`, `spiti.launcherHistory.v2.<namespace>`), delete `v1` schemas in the same change, and pass `python3 apps/ios/scripts/check-ios-guardrails.py`.
