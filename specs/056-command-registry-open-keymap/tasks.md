# Tasks: Command Registry, Open Keymap & Parameterized Launcher Meta-Commands

**Input**: Design documents from `specs/056-command-registry-open-keymap/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/command-registry-and-keymap.md`, `quickstart.md`

**Tests**: Included per `plan.md` Native UI Commitment (runtime `UIHostingController` UIKit hierarchy tests) and `quickstart.md` unit test requirements.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`) for story phases only
- Exact repository-relative file paths included in every task

---

## Phase 1: Setup

**Purpose**: Verify baseline guardrails and prepare the Xcode project specification for the new Swift source and test files.

- [X] T001 Verify baseline guardrails pass on the feature branch by running `python3 apps/ios/scripts/check-ios-guardrails.py` from repository root
- [X] T002 Inspect `apps/ios/project.yml` source and test target glob/membership rules to confirm new files in `apps/ios/Spiti/` and `apps/ios/SpitiTests/` will be picked up by `xcodegen generate --spec apps/ios/project.yml`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core types, open keymap store, platform-agnostic command router, and `LauncherModel` unification that block all user stories.

**⚠️ CRITICAL**: Complete this phase before starting any user story phase.

- [X] T003 [P] Create `CanonicalLogicalPath` enforcing `CanonicalLogicalPath.rawValue` normalization and custom single-value `Codable` per `data-model.md` (`CanonicalLogicalPath.rawValue`) in `apps/ios/Spiti/CanonicalLogicalPath.swift`
- [X] T004 [P] Create `CommandID`, `CommandTarget`, `LauncherPresetSpec`, `LauncherPreset`, `LauncherQuerySelection`, `LauncherCommandPrompt`, and `LauncherPresentationState` per `data-model.md` (`CommandID`, `CommandTarget`, `LauncherPresetSpec.tab`, `LauncherPresetSpec.scopePath`, `LauncherPresetSpec.query`, `LauncherPreset.id`, `LauncherPreset.title`, `LauncherPreset.spec`, `LauncherPresentationState.spec`, `LauncherPresentationState.querySelection`, `LauncherPresentationState.selectionToken`, `LauncherPresentationState.commandPrompt`, `LauncherCommandPrompt.target`, `LauncherCommandPrompt.title`, `LauncherCommandPrompt.verb`) in `apps/ios/Spiti/CommandTarget.swift`
- [X] T005 [P] Update `SpitiPluginHost.launcherCommands()` to return `[(pluginID: String, command: PluginLauncherCommand)]` per `contracts/command-registry-and-keymap.md` so the host constructs deterministic `plugin.<pluginID>.<commandID>` targets in `apps/ios/Spiti/Plugins/SpitiPluginHost.swift`
- [X] T006 Create `KeymapStore`, `KeymapOverride`, `BuiltInCommandDefinition`, `ShortcutHost`, `KeymapScope`, and single declarative `LauncherReservedKeys(isMac:)` per `data-model.md` (`KeymapStore.overrides`, `KeymapStore.presets`, `KeymapStore.isRecording`, `BuiltInCommandDefinition.id`, `BuiltInCommandDefinition.scope`, `BuiltInCommandDefinition.host`, `BuiltInCommandDefinition.isMacOnly`) and `contracts/command-registry-and-keymap.md`, with clean `spiti.keymap.v2` persistence and cross-platform `UIMenuSystem.main.setNeedsRebuild()`, replacing and deleting `apps/ios/Spiti/HotkeysStore.swift`, in `apps/ios/Spiti/KeymapStore.swift`
- [X] T007 Migrate `LauncherPinStore` (`spiti.launcherPins.v2.<namespace>`), `LauncherHistoryStore` (`spiti.launcherHistory.v2.<namespace>`), `LauncherCommandDescriptor.target`, and `LauncherItem` from `LauncherItemKey` + `HotkeyAction` to `CommandTarget` (removing `aliasKeys` and backing `QuickOpenPathFormatting.normalizedFilterPath(_:)` on `CanonicalLogicalPath`) in `apps/ios/Spiti/LauncherModel.swift`
- [X] T008 Replace `WorkspaceCommandActions`, `FocusedWorkspaceCommands`, and `#if targetEnvironment(macCatalyst) MacWorkspaceCommandRouter` with platform-agnostic `WorkspaceCommandRouter`, `CommandMenuCapabilities`, `AppCommandHandler`, `CommandTargetCatalog`, and `CommandDispatchResult` per `data-model.md` (`CommandMenuCapabilities`, `CommandDispatchResult`) and `contracts/command-registry-and-keymap.md`, routing all `SpitiCommands` items (including `window.new`, `location.focus`, and dynamic `CommandMenu("Shortcuts")`) through `router.dispatch(_:input:)` and removing hardcoded `|| actions?.isLauncherOpen == true` guards in `apps/ios/Spiti/SpitiCommands.swift`
- [X] T009 [P] Wire `AppCommandHandler` on `WorkspaceCommandRouter.shared`, update `SpitiMacAppDelegate.buildMenu(with:)` to read `.close` via `KeymapStore.shared.activeBinding(for:isLauncherOpen:)` and dispatch via `WorkspaceCommandRouter.shared.dispatch(.command(id: CommandID.close))`, and delete the `.spitiCreateNewNote` `NotificationCenter` fallback in `apps/ios/Spiti/SpitiApp.swift`
- [X] T010 [P] Update `CalendarView`'s view-local `Today` toolbar shortcut to read `KeymapStore.shared.activeShortcut(for: .command(id: CommandID.calendarToday), isLauncherOpen: WorkspaceCommandRouter.shared.menuCapabilities.isLauncherOpen)` in `apps/ios/Spiti/CalendarView.swift`
- [X] T011 Register per-scene `WorkspaceCommandDispatcher` (`dispatch(_:input:)`), `CommandMenuCapabilities` diff updates, and `CommandTargetCatalog` on `WorkspaceCommandRouter.shared`, updating all launcher command builders (`buildGlobalLauncherCommands`, `buildPathTargetCommands`, `resolveLauncherCommand`) to emit `CommandTarget` in `apps/ios/Spiti/WorkspaceViews.swift`

**Checkpoint**: Foundation compiles cleanly with one `CommandTarget`, one `KeymapStore`, and one platform-agnostic `WorkspaceCommandRouter`.

---

## Phase 3: User Story 1 — Record a Hotkey for Any Item Directly From the Command Palette (Priority: P1) 🎯 MVP

**Goal**: Highlight any bindable item in the Command Palette, press `⌘⇧K` to record/clear/replace its shortcut in-place without dismissing the palette, and immediately invoke it globally via `CommandMenu("Shortcuts")`.

**Independent Test**: Open Launcher (`⌘P`), highlight a note/folder/command/quick action, press `⌘⇧K`, verify `Esc` cancels without dismissing and restores search-field focus, record a chord (including conflict `Replace`/`Cancel`), dismiss Launcher, and trigger the bound target via the new shortcut.

### Implementation for User Story 1

- [X] T012 [P] [US1] Extract shared `HotkeyCaptureView` (`CaptureResponderView` with `pressesBegan`, `UIKeyCommand.inputEscape` with `wantsPriorityOverSystemBehavior = true`, and `@objc func cancelOperation(_:)`), `HotkeyCaptureResult`, and `HotkeyConflictPrompt` into `apps/ios/Spiti/HotkeyCapture.swift`
- [X] T013 [P] [US1] Suspend `.keyboardShortcut(.cancelAction)` and `.onKeyPress(.escape)` while `KeymapStore.shared.isRecording == true` in `apps/ios/Spiti/FloatingPaletteOverlay.swift`
- [X] T014 [US1] Refactor `KeyCommandTextField` in `apps/ios/Spiti/LauncherView.swift` to drive all `.launcher`-scoped shortcuts (`launcher.toggle-pin`, `launcher.record-hotkey`) and `LauncherReservedKeys(isMac:)` from one table in `keyCommands` (removing duplicate `pressesBegan` pin handling) and add an explicit `isFocused: Bool` binding on `QuickOpenTextField` so focus reliably returns after recording
- [X] T015 [US1] Add inline key-capture mode (`⌘⇧K` / `CommandID.launcherRecordHotkey`) on any bindable highlighted `LauncherItem`, inline capture pill (`Type shortcut… · ⌫ clear · Esc cancel`), and native `.bordered` / `.borderedProminent` inline conflict `Replace` / `Cancel` footer bar using `HotkeyCapture.swift` in `apps/ios/Spiti/LauncherView.swift`
- [X] T016 [US1] Ensure `CommandMenu("Shortcuts") { ForEach(keymap.customShortcutEntries) }` dispatches bound notes, folders, scoped commands, quick actions, and plugin commands through `WorkspaceCommandRouter.shared.dispatch(_:input:)` and shows a non-blocking toast on `.staleTarget` / `.unavailable` in `apps/ios/Spiti/WorkspaceViews.swift`

### Tests for User Story 1

- [X] T017 [P] [US1] Add unit tests for `CanonicalLogicalPath` normalization & single-value `Codable`, `KeymapStore` unified overrides, `LauncherReservedKeys` conflict detection, and `activeBinding(for:isLauncherOpen:)` suppression of reserved keys and active `.launcher` bindings (replacing and deleting `apps/ios/SpitiTests/HotkeysTests.swift`) in `apps/ios/SpitiTests/KeymapStoreTests.swift`
- [X] T018 [P] [US1] Add runtime UIKit hierarchy test `testInlineCaptureMountsCaptureResponderViewAndRestoresUITextFieldFocus` (mounting `LauncherView` in `UIHostingController`, asserting `CaptureResponderView` mounts during capture and `KeyCommandTextField` regains focus on cancel) and `CommandTarget` pin/history tests in `apps/ios/SpitiTests/LauncherTests.swift`

**Checkpoint**: User Story 1 (MVP) is independently functional and testable.

---

## Phase 4: User Story 2 — Create and Trigger Pre-Filled Launcher Meta-Commands & Plugin Prompts (Priority: P1)

**Goal**: Save any live Launcher state (`tab`, `scopePath`, `query`) as a named `LauncherPreset` meta-command, trigger it from the palette or via hotkey (opening or mutating an already-open Launcher in-place with cursor at end by default), and support `PluginCommandOutcome.promptLauncher` with `.selectAll` and locked `LauncherCommandPrompt`.

**Independent Test**: Navigate Launcher to Tab 4 (`Paths`), scope to `/projects/spiti`, type `"hello"`, run `"Save Current Launcher View as Command…"`, bind a hotkey to the saved preset, trigger it both while closed and while open on Tab 2 (`Recent`), and verify `Mosaico: Mount Mosaico View` opens/mutates the palette with `.selectAll` and locked prompt where `Return` runs the mount command.

### Implementation for User Story 2

- [X] T019 [US2] Replace `showingLauncher: Bool` with `@State private var launcherPresentation: LauncherPresentationState?` (updating `router.updateCapabilities` `isLauncherOpen` on transitions), wire `.launcherPreset(id:)` dispatch to mutate `launcherPresentation` in-place with a fresh `LauncherPresentationState.selectionToken` and `LauncherQuerySelection.end`, and map `PluginCommandOutcome.promptLauncher` to `LauncherPresentationState` with `LauncherCommandPrompt` and `LauncherQuerySelection.selectAll` in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T020 [US2] Convert `LauncherView` to accept `@Binding var presentation: LauncherPresentationState` (deleting duplicate private `@State` for `selectedTab`, `query`, and `scope`, deriving `LauncherScope` breadcrumbs from `presentation.spec.scopePath` + `store.pathCatalog`), apply one-shot `querySelection` (`.end` vs `.selectAll`) via `selectionToken` in `QuickOpenTextField`, render locked `LauncherCommandPrompt` mode (where `Return` dispatches `prompt.target` with `input: presentation.spec.query` instead of `"Create note"`), and add built-in `"Save Current Launcher View as Command…"` using a native SwiftUI `.alert("Save Launcher Command", isPresented:)` with `TextField` snapshotting `presentation.spec` in `apps/ios/Spiti/LauncherView.swift`
- [X] T021 [US2] Surface saved `KeymapStore.shared.presets` as first-class `LauncherCommand` items (with `target: .launcherPreset(id:)`, derived icon from `scopePath` or `tab.systemImage`, and live hotkey badge) in `buildGlobalLauncherCommands()` and `resolveLauncherCommand(for:)` in `apps/ios/Spiti/WorkspaceViews.swift`

### Tests for User Story 2

- [X] T022 [P] [US2] Add unit tests covering `LauncherPreset` persistence, atomic `KeymapStore.deletePreset(id:)` removing both preset and override, `LauncherPresentationState` re-entrancy (`selectionToken` regeneration without re-selecting on typing), and `LauncherCommandPrompt` submission with typed `input` in `apps/ios/SpitiTests/LauncherTests.swift`

**Checkpoint**: User Stories 1 and 2 both work independently and compose end-to-end.

---

## Phase 5: User Story 3 — Inspect, Edit, and Clean Up Custom Shortcuts & Presets in Settings (Priority: P2)

**Goal**: Show all custom palette bindings and saved launcher presets in Settings → Hotkeys (including Mac Catalyst's separate Settings window), with search, re-record, clear, rename/delete preset, and stale-target indicators.

**Independent Test**: Open Settings → Hotkeys (`⌘,`), search custom shortcuts and saved presets, verify live titles (and `lastKnownTitle` fallback when no workspace window is open), verify stale badge on a deleted path with one-click removal, and verify deleting a preset atomically clears its shortcut.

### Implementation for User Story 3

- [X] T023 [US3] Migrate `HotkeysSettingsView` to `KeymapStore`, shared `HotkeyCapture.swift`, and `WorkspaceCommandRouter.shared.activeCatalog`, adding native `.insetGrouped` `List` sections for **Custom Shortcuts** (live title or `lastKnownTitle` fallback, shortcut pill, stale badge, re-record/clear `.contextMenu` & `.swipeActions`) and **Saved Launcher Commands** (spec summary, rename `.alert`, hotkey recorder, atomic `deletePreset(id:)`) in `apps/ios/Spiti/HotkeysSettingsView.swift`
- [X] T024 [P] [US3] Update Settings entry points instantiating `HotkeysSettingsView` to pass `KeymapStore.shared` in `apps/ios/Spiti/SettingsView.swift`

### Tests for User Story 3

- [X] T025 [P] [US3] Add runtime UIKit hierarchy test `testHotkeysSettingsRendersNativeCollectionListAndCustomSections` (mounting `HotkeysSettingsView` in `NavigationStack` + `UIHostingController` with custom shortcuts and presets, asserting `UICollectionView` exists in the live `UIView` tree) plus stale-target resolution tests in `apps/ios/SpitiTests/KeymapStoreTests.swift`

**Checkpoint**: All three user stories are complete and independently testable.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Regenerate project files, verify guardrails, run unit/UIKit tests, and validate end-to-end flows per `quickstart.md`.

- [X] T026 Regenerate checked-in Xcode project via `xcodegen generate --spec apps/ios/project.yml` and verify `apps/ios/Spiti.xcodeproj/project.pbxproj` includes all new files and removes deleted `HotkeysStore.swift` / `HotkeysTests.swift`
- [X] T027 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and fix any guardrail violations
- [X] T028 Run isolated test suite (`KeymapStoreTests`, `LauncherTests`, `PathQuickActionsTests`, `PluginHostTests`) via `tools/xcode-verify` per `specs/056-command-registry-open-keymap/quickstart.md`
- [X] T029 Verify Mac Catalyst build and live end-to-end flows (in-place recording, `Esc` cancel, conflict replacement, preset creation + re-entrancy, plugin mount prompt, Settings stale cleanup) per `specs/056-command-registry-open-keymap/quickstart.md`

---

## Dependencies & Execution Order

### Phase Dependencies
- **Phase 1 (Setup):** No dependencies.
- **Phase 2 (Foundational):** Depends on Phase 1. Blocks Phases 3, 4, and 5.
- **Phase 3 (US1 — P1 MVP):** Depends on Phase 2.
- **Phase 4 (US2 — P1):** Depends on Phase 2 (and shares `LauncherView.swift` / `WorkspaceViews.swift` edits cleanly after US1's `QuickOpenTextField` focus binding in T014).
- **Phase 5 (US3 — P2):** Depends on Phase 2 + T012 (`HotkeyCapture.swift`). Independent of US2 UI.
- **Phase 6 (Polish):** Depends on Phases 3–5.

### Parallel Opportunities
- **Phase 2:** T003 (`CanonicalLogicalPath.swift`), T004 (`CommandTarget.swift`), and T005 (`Plugins/SpitiPluginHost.swift`) can run in parallel; T009 (`SpitiApp.swift`) and T010 (`CalendarView.swift`) can run in parallel after T008.
- **Phase 3 (US1):** T012 (`HotkeyCapture.swift`) and T013 (`FloatingPaletteOverlay.swift`) can run in parallel; T017 (`KeymapStoreTests.swift`) and T018 (`LauncherTests.swift`) can run in parallel.
- **Phase 5 (US3):** T024 (`SettingsView.swift`) and T025 (`KeymapStoreTests.swift`) can run in parallel with or right after T023 (`HotkeysSettingsView.swift`).

### Parallel Example: User Story 1
```bash
# Run in parallel once Phase 2 finishes:
Task T012: Extract shared HotkeyCapture.swift
Task T013: Suspend FloatingPaletteOverlay Escape while KeymapStore.shared.isRecording

# Run tests in parallel once T014–T016 finish:
Task T017: KeymapStoreTests.swift
Task T018: LauncherTests.swift (UIHostingController hierarchy test)
```

---

## Implementation Strategy

### MVP First (User Story 1)
1. Complete Phases 1–2 (unified `CanonicalLogicalPath`, `CommandTarget`, `KeymapStore`, `WorkspaceCommandRouter`).
2. Complete Phase 3 (US1: inline hotkey recording from Launcher + `CommandMenu("Shortcuts")` dispatch + tests).
3. Validate US1 independently.

### Incremental Delivery
1. Add Phase 4 (US2: saved `LauncherPreset` meta-commands, re-entrant `LauncherPresentationState`, and `PluginCommandOutcome.promptLauncher` support).
2. Add Phase 5 (US3: Settings → Hotkeys Custom Shortcuts & Saved Launcher Commands management + stale target cleanup).
3. Complete Phase 6 (`xcodegen`, `check-ios-guardrails.py`, `tools/xcode-verify`, live Mac Catalyst verification).
