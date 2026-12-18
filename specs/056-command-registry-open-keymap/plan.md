# Implementation Plan: Command Registry, Open Keymap & Parameterized Launcher Meta-Commands

**Branch**: `056-command-registry-open-keymap` | **Date**: 2026-12-18 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/056-command-registry-open-keymap/spec.md` and verified architecture `projects/spiti/work/command-registry-and-open-keymap/architecture` (`VERDICT: PASS` on v4).

## Summary

Unify Spiti+'s shortcut system, command palette, plugin commands, and pre-filled launcher meta-commands around one open `CommandTarget` identity (keyed by self-normalizing `CanonicalLogicalPath` and open `CommandID` strings), one atomic `KeymapStore` (owning both shortcut overrides and saved `LauncherPreset`s), one platform-agnostic `WorkspaceCommandRouter` (`dispatch(_:input:)`, `Equatable` `CommandMenuCapabilities`, `AppCommandHandler`, `activeCatalog`), one declarative `LauncherReservedKeys` table, and a shared `HotkeyCapture.swift` primitive used by both `HotkeysSettingsView` and `LauncherView`.

## Technical Context

**Language/Version**: Swift 6 (`SWIFT_STRICT_CONCURRENCY`), iOS 26.0+ / Mac Catalyst 26.0+
**Primary Dependencies**: SwiftUI, UIKit (`UIMenuSystem`, `UIKeyCommand`, `UIResponder`), `SpitiPluginKit` (local Swift package)
**Storage**: `UserDefaults` with clean canonical `v2` keys (`spiti.keymap.v2`, `spiti.launcherPins.v2.<namespace>`, `spiti.launcherHistory.v2.<namespace>`) — zero legacy `v1` compatibility shims
**Testing**: XCTest (`SpitiTests/KeymapStoreTests.swift`, `SpitiTests/LauncherTests.swift`, `SpitiTests/PathQuickActionsTests.swift`) via `tools/xcode-verify` + `python3 apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS 26.0+ (iPhone, iPad with hardware keyboard) and Mac Catalyst 26.0+
**Project Type**: Native Apple app (`apps/ios/Spiti/`) + local Swift package (`apps/ios/SpitiPluginKit/`)
**Performance Goals**: Zero menu-bar rebuild churn on unrelated view renders (`Equatable` `CommandMenuCapabilities` diffing); instant (<16ms) keymap lookup and inline capture transition
**Constraints**: Strict compliance with `apps/ios/scripts/check-ios-guardrails.py` (Rules 7, 15, 16, 19, 23: `pbxproj` sync via `xcodegen`, no `.md` stripping outside path layer, zero legacy shims, native UIKit/SwiftUI controls only)
**Scale/Scope**: ~10 Swift files in `apps/ios/Spiti/`, 1 package file in `apps/ios/SpitiPluginKit/`, 2 test files in `apps/ios/SpitiTests/`

## Constitution Check

*GATE: Checked pre-design and post-design against `.specify/memory/constitution.md` (v1.1.0).*

| Principle | Status | How Met |
| --- | --- | --- |
| I. Household Control | PASS | All shortcuts and saved presets are strictly local user-triggered actions; no background automation or untrusted input execution. |
| II. Privacy by Default | PASS | 100% local `UserDefaults` storage (`spiti.keymap.v2`); no external network calls or note body logging. |
| III. Clear App Ownership | PASS | Single owner per responsibility (`KeymapStore` for bindings + presets, `WorkspaceViews` for `launcherPresentation`, `WorkspaceCommandRouter` for dispatch + catalog, `CalendarView` for view-local `Today` shortcut). Markdown files remain untouched. |
| IV. Reliable and Reversible Changes | PASS | Atomic `deletePreset(id:)`, explicit conflict confirmation (`Replace` / `Cancel`), `Reset All` in Settings, non-blocking toast on stale targets instead of silent failure. |
| V. Verification on Real Workflows | PASS | Repeatable unit tests (`KeymapStoreTests`, `LauncherTests`), guardrail script (`check-ios-guardrails.py`), and Mac Catalyst / iPad simulator end-to-end verification in [quickstart.md](quickstart.md). |

## Native UI Commitment (`apps/ios/DESIGN.md` & HIG)

Every user-facing surface uses real native SwiftUI/UIKit components (zero hand-rolled mimics, zero `.ultraThinMaterial`/`.thinMaterial` fake chrome):

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test (`UIHostingController`) |
| --- | --- | --- |
| Inline key capture in `LauncherView` | Native `UIViewRepresentable` `HotkeyCaptureView` (`CaptureResponderView: UIView` with `pressesBegan`, `UIKeyCommand.inputEscape`, `cancelOperation(_:)`) + native SwiftUI `Button` (`.buttonStyle(.bordered)` / `.borderedProminent`) for inline conflict `Replace` / `Cancel` | `LauncherTests.testInlineCaptureMountsCaptureResponderViewAndRestoresUITextFieldFocus`: mounts `LauncherView` in `UIHostingController`, triggers recording, asserts `CaptureResponderView` is mounted in the live `UIView` hierarchy and `KeyCommandTextField` (`UITextField`) remains present and regains focus on cancel. |
| Save Current Launcher View as Command… | Native SwiftUI `.alert("Save Launcher Command", isPresented:)` with native `TextField` and `Save` / `Cancel` `Button`s | Covered by native SwiftUI `.alert` presentation (standard `UIAlertController`) + unit test on `KeymapStore.savePreset(_:)`. |
| Settings → Hotkeys (`HotkeysSettingsView`) | Native SwiftUI `List` (`.listStyle(.insetGrouped)` → `UICollectionView`), `.searchable` (`UISearchController`), `Section` (`Custom Shortcuts`, `Saved Launcher Commands`), `.contextMenu` / `.swipeActions`, `.alert`, `ContentUnavailableView.search` | `KeymapStoreTests.testHotkeysSettingsRendersNativeCollectionListAndCustomSections`: mounts `HotkeysSettingsView` inside `NavigationStack` + `UIHostingController` with custom shortcuts and presets, asserts `UICollectionView` exists in the live `UIView` tree (proving native `.insetGrouped` `List`, not a `VStack` mimic). |
| Menu & hardware keyboard shortcuts (`SpitiCommands`) | Native SwiftUI `Commands` (`CommandGroup`, `CommandMenu("Shortcuts")` with `ForEach`, `.keyboardShortcut`) rebuilt via `UIMenuSystem.main.setNeedsRebuild()` on Mac Catalyst and iPadOS | Unit tests on `KeymapStore.customShortcutEntries` and `KeymapStore.activeBinding(for:isLauncherOpen:)`. |
| Stale target feedback | Existing native toast/banner in `WorkspaceViews.swift` | Unit test verifying `WorkspaceCommandDispatcher.dispatch(_:)` returns `.staleTarget` for missing paths. |

## Project Structure

### Documentation (this feature)

```text
specs/056-command-registry-open-keymap/
├── spec.md                                    # Feature specification
├── plan.md                                    # This file
├── research.md                                # Phase 0 research & resolved decisions
├── data-model.md                              # Phase 1 entities & invariants
├── quickstart.md                              # Phase 1 end-to-end validation guide
└── contracts/
    └── command-registry-and-keymap.md         # Cross-package & module contracts
```

### Source Code (repository root)

```text
apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/
└── SpitiPlugin.swift                          # Add PluginLauncherPrompt & PluginCommandOutcome

apps/ios/Spiti/
├── CanonicalLogicalPath.swift                 # New: enforced single-value Codable logical path
├── CommandTarget.swift                        # New: CommandID, CommandTarget, LauncherPresetSpec/Preset, LauncherPresentationState, LauncherCommandPrompt
├── KeymapStore.swift                          # Replaces HotkeysStore.swift: open keymap, presets, BuiltInCommandDefinition, LauncherReservedKeys
├── HotkeyCapture.swift                        # New: shared HotkeyCaptureView, HotkeyCaptureResult, HotkeyConflictPrompt
├── SpitiCommands.swift                        # Platform-agnostic WorkspaceCommandRouter, CommandMenuCapabilities, CommandMenu("Shortcuts")
├── SpitiApp.swift                             # Wire AppCommandHandler, SpitiMacAppDelegate .close via KeymapStore + router, remove .spitiCreateNewNote
├── Plugins/SpitiPluginHost.swift              # Preserve (pluginID, command) in launcherCommands()
├── LauncherModel.swift                        # Migrate LauncherPinStore, LauncherHistoryStore, LauncherCommandDescriptor to CommandTarget; back normalizedFilterPath on CanonicalLogicalPath
├── LauncherView.swift                         # @Binding LauncherPresentationState, inline HotkeyCaptureView, single KeyCommandTextField key table, Save Current Launcher View command
├── FloatingPaletteOverlay.swift               # Suspend .cancelAction / .onKeyPress(.escape) while KeymapStore.shared.isRecording
├── HotkeysSettingsView.swift                  # Consume shared HotkeyCapture.swift, add Custom Shortcuts & Saved Launcher Commands sections via router.activeCatalog
├── WorkspaceViews.swift                       # Own @State launcherPresentation, register WorkspaceCommandDispatcher + CommandMenuCapabilities + activeCatalog on WorkspaceCommandRouter
└── CalendarView.swift                         # Update view-local Today shortcut to KeymapStore.shared.activeShortcut(for: .command(id: CommandID.calendarToday), isLauncherOpen:)

apps/ios/SpitiTests/
├── KeymapStoreTests.swift                     # Replaces HotkeysTests.swift
└── LauncherTests.swift                        # Updated for CommandTarget, CanonicalLogicalPath, LauncherPresentationState, LauncherCommandPrompt
```

**Structure Decision**: Direct in-place unification inside `apps/ios/Spiti/` and `apps/ios/SpitiPluginKit/`, updating `apps/ios/project.yml` (via `xcodegen generate --spec apps/ios/project.yml`) and deleting `HotkeysStore.swift`, `HotkeysTests.swift`, `WorkspaceCommandActions`, `FocusedWorkspaceCommands`, and `MacWorkspaceCommandRouter` in the same wave so zero dual paths remain.

## Complexity Tracking

No Constitution Check violations.
