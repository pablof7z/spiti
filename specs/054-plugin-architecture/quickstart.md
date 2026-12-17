# Quickstart & Validation Guide: Compiled Plugin Architecture (`054-plugin-architecture`)

This guide defines the repeatable end-to-end validation scenarios using a synthetic in-repo test plugin (`echo-test`) and disposable workspaces (per Constitution Principle V).

## Prerequisites

- Rust host toolchain via Bazel (`tools/bazelw`)
- Xcode / Mac Catalyst toolchain via `tools/xcode-verify`
- `xcodegen` installed (`xcodegen generate --spec apps/ios/project.yml`)
- Python 3 for guardrail scripts

## Scenario 1: Build-Time Manifest & Registry Consistency

1. Verify `plugins.yaml` and generated registries are in sync:
   ```bash
   python3 tools/sync-plugins.py --check
   python3 apps/ios/scripts/check-ios-guardrails.py
   python3 apps/android/scripts/check-android-guardrails.py
   ```
2. **Expected**: All checks exit `0`; mutating `plugins.yaml` without regenerating fails `--check` with a clear actionable error.

## Scenario 2: Rust `NamespaceRouter`, Loro Isolation & Synced Mounts

1. Run the host Rust test suite:
   ```bash
   tools/bazelw test //crates/notes-peer/... //apps/backend/...
   ```
2. **Expected**:
   - `NamespaceRouter` resolves Loro notes to `ResolvedPath::Loro`, enabled virtual mounts to `ResolvedPath::Plugin`, disabled mounts to `UnavailablePlugin(DisabledInGroup)`, and uncompiled mounts to `UnavailablePlugin(NotCompiled)`.
   - Exact Loro note wins over colliding virtual path.
   - `list_children`, `read`, `invoke`, and `watch` on `echo-test` produce zero writes to Loro CRDT rooms, SQLite note tables, or `.md` disk mirrors (`reconcile_folder()` remains strictly idempotent).
   - `PluginHookSubscriber` fires on `RoomDelta` only when the plugin is enabled in that group's `.settings.json` and respects `ignore_local` / `ignore_agent_edits`.

## Scenario 3: iOS / Mac Catalyst Unified Selection, Native UI & Runtime Hierarchy Tests

1. Build `notes-peer` for Mac Catalyst and run isolated Xcode unit + UIKit hierarchy tests:
   ```bash
   tools/xcode-verify test \
     -project apps/ios/Spiti.xcodeproj \
     -scheme Spiti \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:SpitiTests/PluginHostTests \
     -only-testing:SpitiTests/WorkspaceNavigatorTests \
     -only-testing:SpitiTests/WorkspaceSidebarTreeTests \
     -only-testing:SpitiTests/LauncherTests \
     -only-testing:SpitiTests/SegmentedEditorTests
   ```
2. **Expected**:
   - `WorkspaceSidebarSelection.path(LogicalPath)` routes Loro notes, view notes, virtual `echo-test` paths, and `UnavailablePlugin` paths through `WorkspaceContentView` across current pane, split pane, tab, and detached window.
   - Positive `UIHostingController` runtime hierarchy tests confirm:
     - `testGroupPluginsSettingsMountsNativeFormAndSwitches` (`UITableView`/`UICollectionView` + `UISwitch`).
     - `testUnavailablePluginViewMountsNativeContentUnavailableView` (`UIContentUnavailableView` + `UIButton`).
     - `testPluginFallbackPreviewMountsNativeScrollView` (`UIScrollView`).
     - `testInspectorWithPluginTabMountsNativeSegmentedControl` (`UISegmentedControl` inside `.inspector(isPresented:)` on both Loro and virtual paths).
     - `testSidebarVirtualMountMountsNativeCollectionListCell` (`UICollectionView` + `UICollectionViewListCell` with lazy expand).
     - `testMentionPopoverMountsGroupedUITableViewSections` (`UITableView` with `numberOfSections >= 2` and `UITableViewCell`s without modifying `.household.json`).
     - `testChecklistItemRowMountsNativePresenceBadge` and `testPluginFencedBlockMountsAndFallsBackToUITextView`.
     - `LauncherTests.testLauncherSurfacesEnabledPluginCommandsOnly` verifies enabled plugin commands appear and disabled commands vanish.
   - Disabling `echo-test` in Group Settings immediately removes all virtual nodes, mentions, commands, and inspector tabs with zero leftover state.

## Scenario 4: Cross-Device Graceful Degradation

1. In a disposable two-peer test (`Peer A` with `echo-test` compiled & enabled, `Peer B` without `echo-test` compiled):
   - Sync `.settings.json` mount binding `/virtual/echo` from `Peer A` to `Peer B`.
   - Resolve `/virtual/echo/item-1` on `Peer B`.
2. **Expected**: `Peer B` resolves `UnavailablePlugin { plugin_id: "echo-test", reason: NotCompiled }` and renders `ContentUnavailableView` — never offering to create a colliding Loro note at `/virtual/echo/item-1`.
