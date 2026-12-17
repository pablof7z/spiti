# Implementation Plan: Compiled Plugin Architecture

**Branch**: `054-plugin-architecture` | **Date**: 2026-12-17 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/054-plugin-architecture/spec.md`

## Summary

Introduce Spiti+'s compiled (`xcaddy`/`Kconfig`-style) native plugin architecture built around a single `LogicalPath` union namespace owned by `NamespaceRouter` in `crates/notes-peer`, with acyclic leaf API crates (`crates/spiti-plugin-api` for Rust, `apps/ios/SpitiPluginKit` for Swift, `:core-domain` for Android). Compiled plugins are selected at build time via `plugins.yaml`, toggled per group in existing Loro-synced `.settings.json` (`crates/notes-peer/src/plugins/config.rs` as sole parser/writer), and integrated across four axes while strictly isolating plugin data from Loro and reusing existing presence (`WorkspaceStore.activePresenceByPath` / `Presentity::External`) and metadata (`PathMetadataStore`) primitives.

## Technical Context

**Language/Version**: Rust 1.99.1 (edition 2024, `rules_rust` 0.75.0), Swift (`SWIFT_VERSION: "5.0"` in `apps/ios/project.yml`) + SwiftUI/UIKit (iOS 26.0 / Mac Catalyst 14.5+), Kotlin JVM 17 / Jetpack Compose (Android `minSdk 29`, `compileSdk 35`), Python 3 (`tools/sync-plugins.py` + guardrails)

**Primary Dependencies**: `loro`, `iroh`, `rusqlite`, `uniffi`, `serde`/`serde_json` (`crates/notes-peer`, `crates/spiti-plugin-api`); `SwiftUI`, `UIKit`, `NotesPeer`, `SpitiPluginKit` (`apps/ios`); Gradle `:core-domain`, `:core-peer`, `:app` (`apps/android`)

**Storage**: Existing Loro `settings` room (`.settings.json` / `SettingsCatalog`) for synced per-group enablement (`plugins.enabled`) and mount bindings (`plugins.mounts`), exclusively parsed/written by `crates/notes-peer/src/plugins/config.rs`. Plugin runtime data is strictly local/ephemeral per device — never persisted in Loro CRDT rooms or `.md` disk mirrors.

**Testing**: `tools/bazelw test //...` (Rust unit + integration + scaling invariants), `tools/xcode-verify test` (Mac Catalyst XCTest + `UIHostingController` runtime UIKit hierarchy tests), `check-ios-guardrails.py` & `check-android-guardrails.py`

**Target Platform**: iOS 26.0+, Mac Catalyst (macOS 14.5+), Android (API 29+), and headless `spiti daemon` (macOS/Linux)

**Project Type**: Multi-platform native app + shared Rust core (`crates/notes-peer`, `crates/spiti-plugin-api`) + Rust CLI/daemon (`apps/backend`)

**Performance Goals**: Zero main-thread I/O or IPC during `WorkspaceSidebarTree.build` (lazy paginated virtual listing only on folder expand via `WorkspaceSidebarOutlineController.onExpandedChange`); zero `LocalNotes.store` mutex blocking during external plugin I/O; zero regression on typing latency (`verify-spiti` Release typing benchmark) and `scaling_invariants` catalog decode counters.

**Constraints**: 100% App Store / iOS Sandbox compliant (no runtime `.dylib` loading, no W^X violations); acyclic build graphs across Cargo/Bazel, XcodeGen/SwiftPM, and Gradle; zero Loro/household pollution when plugins are disabled; exact Loro note wins on path collision; no `Legacy*` decode shims or dual selection paths.

**Scale/Scope**: Core plugin host contracts + `NamespaceRouter` + unified iOS/Mac pane dispatch + synthetic `echo-test` verification plugin across 4 incremental waves. Domain plugins (`mosaico`, `digdig`, `tts29`) build on top in separate follow-up specs.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Compliance Strategy | Status |
| --- | --- | --- |
| **I. Household Control** | All compiled plugins default to **disabled** per group (`plugins.enabled: []`). Toggled per group in Settings (`Personal` on, `Household` off). Write-back (`invoke`) requires explicit user action or enabled hook rule (`CapabilityDenied` if unsupported); disabling immediately stops paths, UI, and hooks. | PASS |
| **II. Privacy by Default** | Plugin data never enters Loro CRDT rooms or household sync; only non-secret mount config syncs via `.settings.json`. Credentials remain in local Keychain / env. | PASS |
| **III. Clear App Ownership** | Spiti+ owns only generic host contracts in leaf API packages (`spiti-plugin-api`, `SpitiPluginKit`, `:core-domain`). External systems own their own plugin crates/packages. Markdown files remain 100% readable/editable without any plugin. | PASS |
| **IV. Reliable & Reversible Changes** | Disabling a plugin leaves zero corrupted notes or `.household.json` entries. Loro notes always win on exact path collision. Mention links (`spiti-entity:...`) degrade to readable `@handle` Markdown. | PASS |
| **V. Verification on Real Workflows** | End-to-end verification uses a synthetic in-repo test plugin (`plugins/echo-test/`) with disposable workspaces, Rust integration tests, and SwiftUI `UIHostingController` runtime UIKit hierarchy tests. | PASS |

## Architectural Ownership & Boundary Matrix

| Concern | Single Owning Boundary | Why No Special Case Is Needed |
| --- | --- | --- |
| Path resolution & mount-point discovery | `crates/notes-peer/src/plugins/router.rs::NamespaceRouter` | Checks `PathResolver::resolve_existing` directly for Loro (no unused `LoroProvider` CRUD wrapper) and exposes `resolve_path` + `workspace_mount_points` over UniFFI; Swift/Kotlin never match globs or branch on note vs. view vs. virtual path. |
| Synced enablement & mount config | `crates/notes-peer/src/plugins/config.rs` (backed by `.settings.json` / `SettingsCatalog`) | Sole parser/writer/validator exposed via typed UniFFI methods (`plugin_group_config`, `set_plugin_enabled`, `upsert_plugin_mount`, `remove_plugin_mount`); zero JSON parsing in Swift/Kotlin. |
| Plugin API types & errors (acyclic) | `crates/spiti-plugin-api` (Rust) & `apps/ios/SpitiPluginKit` (SwiftPM) | Leaf libraries depended on by both host and plugin modules; strictly provider-facing (`VirtualNode.rel_path`, `PluginError`, zero `WorkspacePath`/`LogicalPath` or host routing types) while host config/routing types stay in `crates/notes-peer/src/plugins/{config,router}.rs`. |
| Live agent / subitem presence | `crates/notes-peer/src/presence.rs` (`Presentity::External`) → `WorkspaceStore.activePresenceByPath` | Plugins publish via existing `publish_external_presence`; `ChecklistItemRow` callers (`SegmentedChecklistSection`, `TodosView`, `SegmentedInlineViewSection`) pass an optional `ChecklistPresenceBadge?` into pure `ChecklistItemRow`. |
| Read-only plugin metadata in Inspector | `apps/ios/Spiti/PathMetadata.swift::PathMetadataStore` | Already defines `PathMetadataSource.plugin(String)` with `loro > presence > plugin > frontmatter`. |
| Pane selection, layout & content dispatch | `WorkspaceSidebarSelection.path(String)` + `WorkspaceDestination.path(...)` + `WorkspaceLayoutController` + `WorkspaceContentView` | Eliminates `.note(path:)` / `.home` / `WorkspaceDestination.file` forks and collapses 3 duplicated `switch` blocks (`detailRootContent`, `macSplitLeafRootContent`, `compactRootDestination`) into `WorkspaceContentView`, routing `.loro` directly to existing `WorkspaceDocumentScreen`. |
| `@`-mentions & autocomplete | `apps/ios/Spiti/WorkspaceMentions.swift` + `MentionProvider` + `SegmentedAutocompletePopover` | One canonical `WorkspaceMentions` parser/scheme helper owns both `household-member:` and `spiti-entity:` (routing existing scattered `"household-member:"` prefix checks through it); `.household.json` stays human-only. |
| `⌘P` launcher commands | `apps/ios/Spiti/LauncherCommandProvider.swift` | Core commands and plugin commands register into the existing `LauncherView` pipeline. |
| Fenced code block extraction & rendering | `apps/ios/Spiti/SegmentedDocumentCodec.swift` + `PluginBlockRendererRegistry` | `SegmentedDocumentCodec.parse` extracts `.pluginBlock(language:source:)` ONLY for active enabled plugin fence languages (`single-codec-boundary`); disabled/unregistered languages remain in `.prose`. |
| Background CRDT hooks | `apps/backend/src/daemon.rs` + `apps/backend/src/hooks.rs::spawn_group_hook_watcher` | Spawns watcher whenever `!self.hooks.is_empty() || !plugin_subscribers.is_empty()`, reusing existing `RoomDelta` debounce and loop guards. |

## Native UI Platform Commitments (`apps/ios/`)

Every new or modified iOS / Mac Catalyst UI surface commits to real Apple platform controls and includes a positive `UIHostingController` runtime UIKit hierarchy test in `apps/ios/SpitiTests/PluginHostTests.swift`:

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test |
| --- | --- | --- |
| Group Plugins Settings (`GroupPluginsSettingsView`) | `SwiftUI.Form` / `SwiftUI.List` + `Section` + `Toggle` + `NavigationLink` | `testGroupPluginsSettingsMountsNativeFormAndSwitches` asserts `UITableView`/`UICollectionView` + `UISwitch` in live `UIHostingController` tree. |
| Unavailable Plugin pane (`UnavailablePluginView`) | `SwiftUI.ContentUnavailableView` with native `Button` inside `actions:` | `testUnavailablePluginViewMountsNativeContentUnavailableView` asserts real `UIContentUnavailableView` and `UIButton` in live `UIHostingController` tree (no fallback mimic). |
| Plugin plain-text fallback preview (`PluginPlainTextFallbackView`) | `SwiftUI.ScrollView` + read-only `SwiftUI.Text` (`.textSelection(.enabled)`) | `testPluginFallbackPreviewMountsNativeScrollView` asserts `UIScrollView` in live `UIHostingController` tree. |
| Inspector tab switcher (Loro + virtual paths) | Existing `.inspector(isPresented:)` inside `NavigationSplitView` `detail:` (and `NavigationStack` when `!showsSidebar`) + `Picker` (`.pickerStyle(.segmented)`) decoupled via `InspectorSubject` | `testInspectorWithPluginTabMountsNativeSegmentedControl` asserts `UISegmentedControl` inside live `UIHostingController` tree on both Loro and virtual paths and passes `no-outer-inspector-on-navigation`. |
| Virtual sidebar mount nodes (`WorkspaceSidebarOutlineView`) | Existing `WorkspaceSidebarOutlineView` wrapping `UICollectionView` (`SidebarTreeCollectionView`) + `UICollectionLayoutListConfiguration(appearance: .sidebar)` + `UICollectionViewListCell` (`WorkspaceSidebarTreeCell`) + `UICollectionViewDiffableDataSource` (lazy expand via `onExpandedChange`) | `testSidebarVirtualMountMountsNativeCollectionListCell` asserts `UICollectionView` and `UICollectionViewListCell` in live `UIHostingController` tree with lazy expand invocation. |
| `@`-mention autocomplete popover (`SegmentedAutocompletePopover`) | Existing UIKit `UITableView(frame: .zero, style: .plain)` extended with native grouped sections (`numberOfSections`, `titleForHeaderInSection`, `UITableViewCell`) | `testMentionPopoverMountsGroupedUITableViewSections` asserts `UITableView` with `numberOfSections >= 2` and `UITableViewCell`s. |
| Checklist subitem external presence pill (`ChecklistItemRow`) | Native SwiftUI `Label` + capsule badge passed via optional `ChecklistPresenceBadge?` into pure `ChecklistItemRow` | `testChecklistItemRowMountsNativePresenceBadge` asserts live `UIHostingController` renders the active presence label and omits it when `nil`. |
| Fenced plugin block & fallback (`SegmentedNoteEditor`) | Plugin SwiftUI view mounted for `.pluginBlock` when enabled; falls back to existing `SegmentedProseTextView` (`UITextView`) when disabled | `testPluginFencedBlockMountsAndFallsBackToUITextView` asserts plugin view mounts when enabled and real `UITextView` renders the code block when disabled. |
| Unified `⌘P` plugin commands (`LauncherView`) | Model/provider seam only (`LauncherCommandProvider`) feeding existing `LauncherView` (`ScrollView` + `LazyVStack`, unchanged container) | `LauncherTests.testLauncherSurfacesEnabledPluginCommandsOnly` verifies enabled plugin commands appear and disabled commands vanish. |

## Project Structure

### Documentation (this feature)

```text
specs/054-plugin-architecture/
├── spec.md                              # Feature specification
├── plan.md                              # This file
├── research.md                          # Phase 0 architectural comparison & decisions
├── data-model.md                        # Phase 1 entities & .settings.json schema
├── quickstart.md                        # Phase 1 runnable validation scenarios
└── contracts/
    └── plugin-host-contracts.md         # Rust, UniFFI, Swift, Android, and plugins.yaml contracts
```

### Source Code (repository root)

```text
plugins.yaml                                            # Single build-time plugin manifest
tools/sync-plugins.py                                   # Generates thin registry glue & --check guardrail

crates/spiti-plugin-api/                                # Leaf Rust trait & value crate (zero dep on notes-peer)
├── Cargo.toml
├── BUILD.bazel
└── src/lib.rs                                          # PathProvider, SpitiRustPlugin, PluginHookSubscriber, PluginError

crates/notes-peer/src/plugins/
├── mod.rs                                              # PluginRegistry + re-exports
├── config.rs                                           # Sole parser/writer/validator of plugins.enabled & plugins.mounts in .settings.json
├── router.rs                                           # NamespaceRouter (PathResolver + compiled PathProviders + workspace_mount_points)
└── generated_registry.rs                               # Generated from plugins.yaml

crates/notes-peer/src/ffi.rs                            # Typed UniFFI methods on LocalNotes (lock-free PathProvider dispatch)
apps/backend/src/daemon.rs                              # Spawns hook watcher when shell hooks OR plugin subscribers exist
apps/backend/src/hooks.rs                               # Wires PluginHookSubscriber into spawn_group_hook_watcher

apps/ios/SpitiPluginKit/                                # Leaf SwiftPM package (depends only on SwiftUI + NotesPeer)
├── Package.swift
└── Sources/SpitiPluginKit/SpitiPlugin.swift            # SpitiUIPlugin, PluginHostContext, PluginInspectorTab, MentionEntity, PluginLauncherCommand

apps/ios/Spiti/Plugins/
├── SpitiPluginHost.swift                               # Central runtime registry filtered by group plugins.enabled
├── WorkspaceContentView.swift                          # Single pane content router (replaces 3 duplicated switch blocks; routes .loro → WorkspaceDocumentScreen)
├── UnavailablePluginView.swift                         # Native ContentUnavailableView
├── PluginPlainTextFallbackView.swift                   # Native ScrollView + selectable read-only Text fallback
├── GroupPluginsSettingsView.swift                      # Native Form/Toggle settings screen per group
└── GeneratedPluginRegistry.swift                       # Generated from plugins.yaml

apps/ios/Spiti/
├── WorkspaceSplitView.swift                            # Unifies selection to .path(String), uses WorkspaceContentView, decouples PropertiesInspectorState via InspectorSubject
├── WorkspaceLayoutModels.swift                         # Updates WorkspaceSidebarSelection Codable for .path(String)
├── WorkspaceLayoutController.swift                     # Validates .path(LogicalPath) against NamespaceRouter so virtual panes aren't evicted
├── WorkspaceNavigator.swift                            # Routes .path(String) uniformly
├── WorkspaceViews.swift                                # Unifies WorkspaceDestination.path(...), extracts LauncherCommandProvider
├── WorkspaceSidebarTree.swift & WorkspaceSidebarOutlineView.swift  # Renders Rust-returned mount points + lazy expand via onExpandedChange
├── WorkspaceMentions.swift & SegmentedAutocompletePopover.swift    # Single parser for household-member + spiti-entity; grouped UITableView sections
├── SegmentedDocumentCodec.swift & SegmentedNoteEditor.swift        # Extracts .pluginBlock for enabled fence languages + dispatches PluginBlockRendererRegistry
└── SegmentedChecklistSection.swift                     # Passes WorkspaceStore.activePresenceByPath badge into pure ChecklistItemRow

apps/android/core-domain/src/main/kotlin/io/f7z/spiti/plugin/
└── SpitiAndroidPlugin.kt                               # Parity host interface (implemented in Android follow-up wave)

plugins/echo-test/                                      # Synthetic in-repo verification plugin (test_only: true)
├── rust/                                               # Depends on crates/spiti-plugin-api
└── ios/                                                # Local SwiftPM package depending on apps/ios/SpitiPluginKit
```

**Structure Decision**: Extends the existing monorepo layout with acyclic leaf API packages (`crates/spiti-plugin-api`, `apps/ios/SpitiPluginKit`, existing `:core-domain`) and a `plugins/` root selected by `plugins.yaml`. Keeps Spiti+ core strictly free of domain-specific plugin code.

## Phased Delivery Waves

1. **Wave 1 — Leaf Rust API & Core (`crates/spiti-plugin-api`, `crates/notes-peer/src/plugins/{config,router}`, `plugins/echo-test/rust`, typed UniFFI exports, `daemon.rs` + `hooks.rs` `PluginHookSubscriber`)**:
   - Proves acyclic build, `NamespaceRouter` + `workspace_mount_points`, Loro precedence, hard Loro isolation, lock-free `poll_delta`, `UnavailablePlugin`, and zero-`hooks.json` daemon hook dispatch via `tools/bazelw test //...`.
2. **Wave 2 — Leaf SwiftPM Package, Unified Pane Dispatch & Virtual Sidebar (`SpitiPluginKit`, `WorkspaceSidebarSelection.path`, `WorkspaceDestination.path`, `WorkspaceLayoutController`, `WorkspaceContentView`, `UnavailablePluginView`, `PluginPlainTextFallbackView`, `WorkspaceSidebarOutlineView` lazy expand, `GroupPluginsSettingsView`, `plugins.yaml` + `tools/sync-plugins.py`)**:
   - Eliminates `.note(path:)`, `WorkspaceDestination.file`, and the 3 duplicated selection `switch` blocks in one wave; adds runtime UIKit hierarchy tests and guardrail checks.
3. **Wave 3 — Chrome & Enrichment Seams (`WorkspaceMentions` + grouped `UITableView` `SegmentedAutocompletePopover`, `LauncherCommandProvider`, `InspectorSubject` + segmented `.inspector`, `SegmentedDocumentCodec.pluginBlock` + `PluginBlockRendererRegistry`, `ChecklistItemRow` external presence pill)**:
   - Wires all 4 plugin axes cleanly with `plugins/echo-test/ios` proving every seam end to end in `PluginHostTests` + `SegmentedEditorTests`.
4. **Wave 4 — Android Parity Wiring (`:core-domain` `SpitiAndroidPlugin` + `:core-peer` UniFFI bindings + `settings.gradle.kts` sync)**:
   - Verified on M1 via Gradle JVM + emulator tests.

## Complexity Tracking

No Constitution violations. Acyclic leaf API packages (`crates/spiti-plugin-api`, `apps/ios/SpitiPluginKit`) are the minimum structure required by Cargo/Bazel/SwiftPM to compile optional plugin modules without cycles. All runtime behaviors reuse existing Spiti+ primitives (`LogicalPath`, `SettingsCatalog`, `Presentity::External`, `WorkspaceStore.activePresenceByPath`, `PathMetadataStore`, `WorkspaceDocumentScreen`, `.inspector`, `WorkspaceSidebarOutlineView`, `LauncherView`).
