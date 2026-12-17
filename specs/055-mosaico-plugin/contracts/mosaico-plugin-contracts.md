# Contracts: Mosaico Compiled Plugin (`055-mosaico-plugin`)

## 1. Manifest Entry (`plugins.yaml`)

```yaml
  - id: mosaico
    rust_crate: plugins/mosaico/rust
    swift_package: plugins/mosaico/ios
    swift_tests: plugins/mosaico/ios/Tests/SpitiMosaicoPluginTests
    platforms: [macos, daemon]
    macos_entitlements:
      home_relative_read_write: ["/.mosaico/"]
      home_relative_read_only: ["/.spiti/daemon/"]
    test_only: false
```

- **Platform gating**:
  - Rust: `tools/sync-plugins.py` generates target-cfg entries (`#[cfg(any(target_os = "macos", target_abi = "macabi"))]`) inside `crates/notes-peer/src/plugins/generated_registry.rs` and `[target.'cfg(any(target_os = "macos", target_abi = "macabi"))'.dependencies]` in `crates/notes-peer/Cargo.toml` directly from `plugins.yaml`'s `platforms: [macos, daemon]`. `apps/ios/scripts/build-notes-peer.sh` contains **zero** hardcoded plugin names.
  - Swift: `plugins/mosaico/ios` wraps Mac-only views/registration in `#if targetEnvironment(macCatalyst) || os(macOS)` so XcodeGen's single `Spiti` target compiles cleanly for both iOS and Mac Catalyst while excluding `MosaicoUIPlugin` from iOS runtime.
  - Mac Catalyst Sandbox: `plugins.yaml` declares optional `macos_entitlements` (`home_relative_read_write: ["/.mosaico/"]`, `home_relative_read_only: ["/.spiti/daemon/"]`) and `tools/sync-plugins.py` generates `apps/ios/SpitiMacCatalyst.entitlements` from a plugin-agnostic `apps/ios/SpitiMacCatalyst.base.entitlements` template (iOS `AssociatedDomains.entitlements` stays untouched). `plugins/mosaico/rust` resolves the real user home via `getpwuid(getuid())->pw_dir` when `HOME` points inside a sandbox container.

## 2. Rust Plugin Crate (`plugins/mosaico/rust`)

Depends ONLY on `crates/spiti-plugin-api` + `serde` + `serde_json` + `libc` (zero dependency on `crates/notes-peer`):
- `pub struct MosaicoPlugin` implementing `SpitiRustPlugin`:
  - `descriptor()`: `id = "mosaico"`, `display_name = "Mosaico"`, `capabilities = { provides_paths: true, supports_write_back: true, provides_hooks: false }`.
  - `path_provider()` → `Some(Arc<MosaicoPathProvider>)` backed by `MosaicoSocketClient`:
    - Always normalizes channel refs to `#`-prefixed full paths (`#household`, `#household/android`).
    - Filters `channel_search` results to exact `channel.ref == target_channel` (no subchannel leakage).
    - `poll_delta` uses `tail` (`backfill: 20`, `since`) with `set_read_timeout(Some(timeout))`, deduplicating against `since_cursor` and handling `<EOF>` as a recoverable error so messages between `read()` and `poll_delta()` are never dropped.
    - `signer.rs` resolves ONLY operator signing keys (`MOSAICO_NSEC` → `~/.spiti/daemon/mosaico-dispatch.nsec` → `~/.mosaico/config.json` `userNsec`), NEVER `mosaicoPrivateKey` (which Mosaico filters out of `channel_search`/`channel_read`).

## 3. Swift Package (`plugins/mosaico/ios`)

Local SwiftPM package depending ONLY on `SwiftUI` + `SpitiPluginKit` (zero dependency on `Spiti` app target internals):
- `public final class MosaicoUIPlugin: SpitiUIPlugin`:
  - `pluginID = "mosaico"`
  - `registeredFenceLanguages = ["mosaico"]`
  - Uses `context.mountPoints(for: "mosaico")` to resolve nearest ancestor/sibling mount for note-scoped surfaces (`inspectorTab`, `makeFencedBlockView`) and aggregate across all configured mounts for global surfaces (`mentionEntities`, `launcherCommands`), degrading cleanly to `ContentUnavailableView` when 0 mounts exist.
  - Uses `context.noteProperties(for: logicalPath)["mosaico-agent"]` in `inspectorTab` (zero YAML parsing in plugin).
  - `makeResourceView(for:logicalPath:context:)`:
    - `"mosaico.channel"` → `MosaicoChannelView`
    - `"mosaico.session"` → `MosaicoSessionView` (backed by shared `MosaicoSessionDetailView` + `MosaicoReplyComposer`)
    - `"mosaico.roster"` → `MosaicoRosterView`
    - `"mosaico.channels_index"` / `"mosaico.sessions_index"` → `MosaicoIndexListView` (backed by `context.listVirtualChildren`)
  - `makeFencedBlockView(language:source:noteLogicalPath:context:)` → `MosaicoRosterBlockView`
  - `inspectorTab(for:context:)` → `PluginInspectorTab(id: "mosaico", title: "Mosaico", systemImage: "bubble.left.and.text.bubble.right")` rendering `MosaicoInspectorView` (thin wrapper resolving `mosaico-agent` and composing shared `MosaicoSessionDetailView`)
  - `mentionEntities(query:context:)` → async TTL-cached list from `readVirtualResource` on configured mounts (`mosaico.roster`), split into `.activeEphemeral` and `.permanent`.
  - `launcherCommands(context:)` → `"Open Mosaico Channels"` (calls `context.openPath` on primary mount's `/channels`), `"Refresh Mosaico Roster"`.

## 4. Native UI Component Commitments (`plugins/mosaico/ios`)

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test (`plugins/mosaico/ios/Tests/SpitiMosaicoPluginTests/MosaicoPluginTests.swift`) |
| --- | --- | --- |
| `MosaicoChannelView` | `SwiftUI.List` (messages) + `SwiftUI.Picker` (`.pickerStyle(.menu)` target agent selector) + `SwiftUI.TextField` + `SwiftUI.Button` (send) + `SwiftUI.ContentUnavailableView` (daemon offline/empty) | `testMosaicoChannelViewMountsNativeListPickerAndOfflineState` asserts `UICollectionView`/`UITableView`, a menu-backed `UIButton` (`showsMenuAsPrimaryAction == true || menu != nil`), send `UIButton`, `UITextField`, and `UIContentUnavailableView` (offline) in live `UIHostingController`. |
| `MosaicoSessionView` (composes `MosaicoSessionDetailView`) | `SwiftUI.List` (`Section` status + `Section` messages) + `SwiftUI.TextField` + `SwiftUI.Button` (send) + `SwiftUI.ContentUnavailableView` (daemon offline) | `testMosaicoSessionViewMountsNativeListComposerAndOfflineState` asserts `UICollectionView`/`UITableView`, `UITextField`, `UIButton`, and `UIContentUnavailableView` (offline) in live `UIHostingController`. |
| `MosaicoInspectorView` (thin wrapper composing `MosaicoSessionDetailView`) | `SwiftUI.List` (via shared `MosaicoSessionDetailView`) + `SwiftUI.TextField` + `SwiftUI.Button` + `SwiftUI.ContentUnavailableView` (unbound note or daemon offline) rendered inside `.inspector(isPresented:)` | `testMosaicoInspectorViewMountsSharedSessionListAndUnboundState` asserts `UICollectionView`/`UITableView` + `UITextField` + `UIButton` when bound, and `UIContentUnavailableView` when unbound/offline. |
| `MosaicoRosterView` | `SwiftUI.List` + `SwiftUI.Section` (Active Sessions, Permanent Agents) + `SwiftUI.LabeledContent` + `SwiftUI.ContentUnavailableView` (offline/empty) | `testMosaicoRosterViewMountsNativeListAndOfflineState` asserts `UICollectionView`/`UITableView` when populated and `UIContentUnavailableView` when offline/empty. |
| `MosaicoIndexListView` (`channels_index` / `sessions_index`) | `SwiftUI.List` + `SwiftUI.Button` rows calling `context.openPath` + `SwiftUI.ContentUnavailableView` (empty/offline) | `testMosaicoIndexListViewMountsNativeListAndOfflineState` asserts `UICollectionView`/`UITableView` + `UIButton` rows when populated and `UIContentUnavailableView` when empty/offline. |
| `MosaicoRosterBlockView` (inline ```` ```mosaico ```` block) | `SwiftUI.GroupBox` + `SwiftUI.LabeledContent` + `SwiftUI.Button` (Refresh) + `SwiftUI.ContentUnavailableView` (offline/unmounted) | `testMosaicoRosterBlockViewMountsNativeControlsAndOfflineState` asserts refresh `UIButton` when populated and `UIContentUnavailableView` when offline/unmounted in live `UIHostingController`. |
