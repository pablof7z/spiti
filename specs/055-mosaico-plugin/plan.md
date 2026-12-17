# Implementation Plan: Mosaico Compiled Plugin

**Branch**: `055-mosaico-plugin` | **Date**: 2026-12-17 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/055-mosaico-plugin/spec.md` (builds on `specs/054-plugin-architecture/plan.md`)

## Summary

Implement `plugins/mosaico/` — the first real compiled Spiti+ plugin — strictly against the generic leaf APIs of `054-plugin-architecture` (`crates/spiti-plugin-api` and `apps/ios/SpitiPluginKit`). `plugins/mosaico/rust` speaks directly to `~/.mosaico/daemon.sock` over NDJSON (`channel_list`, `channel_search`, `operator_sessions`, `agent_inventory`, `session_send`, `dispatch`) with local-only operator signing key resolution (never `mosaicoPrivateKey`), while `plugins/mosaico/ios` provides native SwiftUI views for virtual channels, live sessions, container indexes, the docked `.inspector` Mosaico tab (composing shared `MosaicoSessionDetailView`), ```` ```mosaico ```` roster blocks, ephemeral + permanent `@`-mentions, and `⌘P` commands.

## Technical Context

**Language/Version**: Rust 1.99.1 (edition 2024, `rules_rust` 0.75.0), Swift (`SWIFT_VERSION: "5.0"`) + SwiftUI/UIKit (Mac Catalyst 14.5+ / iOS 26.0 SDK)

**Primary Dependencies**: `crates/spiti-plugin-api`, `serde`, `serde_json`, `libc` (Rust); `SwiftUI`, `SpitiPluginKit` (SwiftPM). Zero dependency on `crates/notes-peer` internals or `Spiti` app target internals.

**Storage**: Zero Loro storage; reads live state from `~/.mosaico/daemon.sock` and group mount options from `ProviderContext.options_json`. Operator signing keys resolved locally (`MOSAICO_NSEC` → `~/.spiti/daemon/mosaico-dispatch.nsec` → `~/.mosaico/config.json` `userNsec`; NEVER `mosaicoPrivateKey`) strictly inside Rust.

**Testing**: `tools/bazelw test //plugins/mosaico/rust/...` (mock `UnixListener`), `tools/xcode-verify test -only-testing:SpitiTests/MosaicoPluginTests` (synced from `plugins/mosaico/ios/Tests/SpitiMosaicoPluginTests` via `tools/sync-plugins.py`), `check-ios-guardrails.py`, plus live validation against `~/.mosaico/daemon.sock` in `Personal` group.

**Target Platform**: Mac Catalyst (`target_abi = "macabi"` / `#if targetEnvironment(macCatalyst)`) and `spiti daemon` (`target_os = "macos"`), wired strictly via `plugins.yaml` → `tools/sync-plugins.py` target-cfg generation (zero hardcoded plugin names in `build-notes-peer.sh`). Excluded from iOS runtime (`UnavailablePlugin(NotCompiled)`). Optional Mac Catalyst sandbox exceptions (`/.mosaico/` read-write, `/.spiti/daemon/` read-only) are declared on the `mosaico` entry in `plugins.yaml` and synthesized into `apps/ios/SpitiMacCatalyst.entitlements` from `SpitiMacCatalyst.base.entitlements` (iOS `AssociatedDomains.entitlements` unchanged).

**Project Type**: Optional compiled plugin module (`plugins/mosaico/{rust,ios}`).

**Performance Goals**: All socket I/O runs off main thread and outside `LocalNotes.store` mutex; `poll_delta` bounded by timeout with `id` deduplication (zero missed messages between `read()` and `poll_delta()`); `@`-mention entity list served from an in-memory TTL cache refreshed asynchronously so typing `@` never blocks keystrokes.

**Constraints**: Zero Mosaico-specific code or hardcoded `"mosaico"` branches in Spiti+ core; zero secrets in `.settings.json`, UniFFI, Swift, or logs; never send `PleaseExit` to Mosaico daemon on protocol skew; exact `#`-prefixed channel filtering in `channel_search`.

## Constitution Check

| Principle | Compliance Strategy | Status |
| --- | --- | --- |
| **I. Household Control** | Disabled by default per group; enabled only in `Personal` (`Household` untouched). All `session_send` / `dispatch` actions require explicit user submit. | PASS |
| **II. Privacy by Default** | Local Unix socket IPC only; no chatter synced to Loro; operator signing keys never leave `plugins/mosaico/rust` and never enter logs or `.settings.json`. | PASS |
| **III. Clear App Ownership** | All Mosaico protocol/UI code lives strictly inside `plugins/mosaico/`; Spiti+ core remains 100% plugin-agnostic, exposing only generic `PluginHostContext` methods (`mountPoints`, `noteProperties`, `openPath`, virtual resource RPCs). | PASS |
| **IV. Reliable & Reversible Changes** | Disabling `mosaico` immediately removes all Mosaico mounts, mentions, commands, and inspector tabs with zero leftover Loro state. | PASS |
| **V. Verification on Real Workflows** | Mock Unix-socket Rust tests + `UIHostingController` hierarchy tests + live validation against `~/.mosaico/daemon.sock` in `Personal`. | PASS |

## Architectural Ownership & Boundary Matrix

| Concern | Single Owning Boundary | Why No Special Case Is Needed |
| --- | --- | --- |
| Mosaico NDJSON socket IPC & handshake | `plugins/mosaico/rust/src/client.rs::MosaicoSocketClient` | Isolated inside plugin crate; zero subprocesses, timeout-bounded, never sends `PleaseExit`, resolves real user home via `getpwuid` under sandbox. |
| Local operator signing key resolution | `plugins/mosaico/rust/src/signer.rs` | Resolves only operator keys (`MOSAICO_NSEC` / `mosaico-dispatch.nsec` / `userNsec`, never `mosaicoPrivateKey`); keeps secrets out of `.settings.json`, UniFFI, Swift, and logs. |
| Virtual channels, sessions & roster `PathProvider` | `plugins/mosaico/rust/src/provider.rs::MosaicoPathProvider` | Implements generic `spiti_plugin_api::PathProvider` with mount-relative `rel_path` (bare handles `sessions/<handle>`, `#`-prefixed channel filtering, single `mosaico.roster` source for sessions + permanent agents). |
| Multi-mount discovery & note frontmatter access | `SpitiPluginKit.PluginHostContext` (`mountPoints(for:)`, `noteProperties(for:)`, `openPath(_:)`) | Generic host primitives for all plugins; zero hardcoded mount paths and zero YAML parsing inside `plugins/mosaico/ios`. |
| Session detail, message row & reply composer | `MosaicoSessionDetailView.swift` + `MosaicoReplyComposer.swift` + `MosaicoMessageRow.swift` | Shared native `SwiftUI` primitives reused across `MosaicoChannelView`, `MosaicoSessionView`, and `MosaicoInspectorView` (zero duplicated composer or message-row logic). |

## Native UI Platform Commitments (`plugins/mosaico/ios`)

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test (`plugins/mosaico/ios/Tests/SpitiMosaicoPluginTests/MosaicoPluginTests.swift`) |
| --- | --- | --- |
| `MosaicoChannelView` | `SwiftUI.List` + `SwiftUI.Picker` (`.pickerStyle(.menu)`) + `SwiftUI.TextField` + `SwiftUI.Button` (send) + `SwiftUI.ContentUnavailableView` (offline/empty) | `testMosaicoChannelViewMountsNativeListPickerAndOfflineState` asserts `UICollectionView`/`UITableView`, menu-backed `UIButton` (`showsMenuAsPrimaryAction == true || menu != nil`), send `UIButton`, `UITextField`, and `UIContentUnavailableView` (offline) in live `UIHostingController`. |
| `MosaicoSessionView` (composes `MosaicoSessionDetailView`) | `SwiftUI.List` (`Section` status + `Section` messages) + `SwiftUI.TextField` + `SwiftUI.Button` + `SwiftUI.ContentUnavailableView` (offline) | `testMosaicoSessionViewMountsNativeListComposerAndOfflineState` asserts `UICollectionView`/`UITableView`, `UITextField`, `UIButton`, and `UIContentUnavailableView` (offline) in live `UIHostingController`. |
| `MosaicoInspectorView` (thin wrapper composing `MosaicoSessionDetailView`) | `SwiftUI.List` (via shared `MosaicoSessionDetailView`) + `SwiftUI.TextField` + `SwiftUI.Button` + `SwiftUI.ContentUnavailableView` (unbound/offline) inside `.inspector(isPresented:)` | `testMosaicoInspectorViewMountsSharedSessionListAndUnboundState` asserts `UICollectionView`/`UITableView` + `UITextField` + `UIButton` when bound, and `UIContentUnavailableView` when unbound/offline. |
| `MosaicoRosterView` (`mosaico.roster`) | `SwiftUI.List` + `SwiftUI.Section` + `SwiftUI.LabeledContent` + `SwiftUI.ContentUnavailableView` (offline/empty) | `testMosaicoRosterViewMountsNativeListAndOfflineState` asserts `UICollectionView`/`UITableView` when populated and `UIContentUnavailableView` when offline/empty. |
| `MosaicoIndexListView` (`channels_index` / `sessions_index`) | `SwiftUI.List` + `SwiftUI.Button` rows + `SwiftUI.ContentUnavailableView` (empty/offline) | `testMosaicoIndexListViewMountsNativeListAndOfflineState` asserts `UICollectionView`/`UITableView` + `UIButton` rows when populated and `UIContentUnavailableView` when empty/offline. |
| `MosaicoRosterBlockView` (inline ```` ```mosaico ```` block) | `SwiftUI.GroupBox` + `SwiftUI.LabeledContent` + `SwiftUI.Button` (Refresh) + `SwiftUI.ContentUnavailableView` (offline/unmounted) | `testMosaicoRosterBlockViewMountsNativeControlsAndOfflineState` asserts refresh `UIButton` when populated and `UIContentUnavailableView` when offline/unmounted in live `UIHostingController`. |

## Project Structure

```text
apps/ios/SpitiMacCatalyst.base.entitlements     # Plugin-agnostic base Mac Catalyst entitlements (sync-plugins.py merges plugins.yaml macos_entitlements into SpitiMacCatalyst.entitlements)

plugins/mosaico/
├── rust/
│   ├── Cargo.toml
│   ├── BUILD.bazel
│   └── src/
│       ├── lib.rs                              # MosaicoPlugin: SpitiRustPlugin
│       ├── client.rs                           # MosaicoSocketClient (NDJSON over ~/.mosaico/daemon.sock)
│       ├── signer.rs                           # Local-only operator signing key resolver
│       └── provider.rs                         # MosaicoPathProvider: PathProvider
└── ios/
    ├── Package.swift                           # Local SwiftPM package depending on SpitiPluginKit
    ├── Sources/SpitiMosaicoPlugin/
    │   ├── MosaicoUIPlugin.swift               # SpitiUIPlugin conformance + multi-mount resolution + mount-keyed async TTL roster cache
    │   ├── MosaicoModels.swift                 # Codable DTOs for channel/session/roster JSON
    │   ├── MosaicoMessageRow.swift             # Shared native message row (reused by ChannelView & SessionDetailView)
    │   ├── MosaicoReplyComposer.swift          # Shared native TextField + Button composer (reused by ChannelView & SessionDetailView)
    │   ├── MosaicoSessionDetailView.swift      # Shared native List composing MosaicoMessageRow + MosaicoReplyComposer
    │   ├── MosaicoChannelView.swift            # Native List channel stream + menu Picker + MosaicoReplyComposer
    │   ├── MosaicoSessionView.swift            # Virtual session resource wrapper around MosaicoSessionDetailView
    │   ├── MosaicoInspectorView.swift          # Docked Inspector tab resolving note's mosaico-agent → MosaicoSessionDetailView
    │   ├── MosaicoRosterView.swift             # Native List roster view for mount root (mosaico.roster)
    │   ├── MosaicoIndexListView.swift          # Native List index view for channels_index & sessions_index
    │   └── MosaicoRosterBlockView.swift        # Native GroupBox live roster for ```mosaico blocks
    └── Tests/SpitiMosaicoPluginTests/
        └── MosaicoPluginTests.swift            # Plugin-owned UIHostingController hierarchy & mention tests (wired via sync-plugins.py)
```

## Complexity Tracking

No Constitution violations. Zero Mosaico logic leaks into Spiti+ core; Mac Catalyst temporary sandbox exception is scoped strictly to `SpitiMacCatalyst.entitlements` (direct local Mac distribution, never iOS App Store).
