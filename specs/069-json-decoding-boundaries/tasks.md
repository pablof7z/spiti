# Tasks: JSON Decoding Boundary Consolidation

**Input**: `spec.md`, `plan.md`, and `/Users/pablofernandez/.gemini/antigravity-cli/brain/9ae11314-c475-42ce-86a2-8a099c30e942/scratch/architecture_draft.md`

## Phase 1: Wave 1 — Rust + UniFFI + Android/Swift FFI Glue
- [X] T001 Introduce `JsonObject` in `crates/spiti-plugin-api/src/lib.rs`, `SpitiRustPlugin::patch_mount_options`, `&Value` + `Result<Value, PluginError>` on `invoke_note_action`, drop dead `ok: bool` on `ProviderActionResult`, `BTreeMap<String, Value>` on `PluginHookContext.properties`, delete `PATCH_MOUNT_OPTIONS_QUERY`
- [X] T002 Migrate `crates/notes-peer/src/ffi.rs` and `crates/notes-peer/src/plugins/{mod,config,ffi}.rs` to `mutate_settings_map`, `JsonObject` end-to-end, bulk `plugin_group_settings()`, `invoke_plugin_note_action_internal`, delete `plugin_group_settings_json` and `invoke_plugin_note_action_with_context`
- [X] T003 Migrate `plugins/mosaico/rust/`, `plugins/pad/rust/`, and `plugins/echo-test/rust/` to typed actions, `JsonObject`, shared direct-channel DTO/poll helpers, `MosaicoDiskConfig`, `NostrProfileContent`, `PadNoteAction`, `EchoActionPayload`
- [X] T004 Migrate `crates/spiti-host/src/{control_socket,search_engine,cli_path,hooks,cli_session,mac_ipc,tree_edit}.rs` and `apps/backend/src/bin/{spiti,spiti_commands/mod,spiti_commands/search,spiti_commands/run}.rs` to `ControlRequest::PluginAction` `Value`, typed `SearchSnapshot` + `SearchEvalResponse` + `rpc_typed<T>`, `MosaicoCliSessionsResponse`, and `mac_ipc.rs` single-decode + `HookEvent::parse`
- [X] T005 Update Android Kotlin callers (`SpitiPluginHost.kt`, `PadPluginInstrumentedTest.kt`) and Rust tests for removed `ok: bool` and updated UniFFI exports; run `tools/bazelw test //...`, `tools/rust-fmt`, and `check-android-guardrails.py`
- [X] T006 Rebuild UniFFI Swift bindings / XCFrameworks (`apps/ios/scripts/build-notes-peer.sh` and `SpitiHost` if changed)

## Phase 2: Wave 2 — `SpitiPluginKit` + Host Bridges + All 5 Swift Plugins
- [X] T007 Add `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PluginJSONBoundary.swift` (`fileprivate SpitiPluginJSON`, `OpaqueJSONDecodeCache`, `PluginTransportError`, `CommandValue.canonicalStorageKey`, `PluginPaneDescriptor`, `PluginMountBinding`, typed `PluginHostContext` / `PluginNoteDataHost`, `@_spi(SpitiHostTransport)` raw transport protocols); delete all 4 raw wire structs, `CommandValue.decodeJSON*`/`encodedJSON*`, `updatePluginPane` `payloadJSON:`, and `upsertMount` overloads
- [X] T008 Add `apps/ios/Spiti/Bridges/BlockingFFIRunner.swift`, `apps/ios/Spiti/Bridges/SpitiPluginHostTransport.swift` (merging `SpitiPluginHostQueries.swift` + `PluginProviderFFI` + `PluginHostSnapshot` + per-host `PluginHostTransportState`), and `apps/ios/Spiti/Bridges/SpitiPluginNoteDataBridge.swift` (CRDT-safe `Result` capture); update `SpitiPluginHost.swift` and `PluginPlainTextFallbackView.swift`
- [X] T009 Migrate Mosaico iOS plugin (`MosaicoResourceClient`, `MosaicoMountStore` with 4-key vs 5-field filter types + `.invalid` short-circuit, `MosaicoActionsStore`, delete dead `MosaicoActionsSettingsView` & `MosaicoResourceAction.swift`)
- [X] T010 Migrate Pad (`PadAnnotationViews.swift` + typed actions), TTS29 (`Transports/TTS29PlayerBridgeClient.swift` + `TTS29PanePayload.init(from:)`), MacRelauncher (`Transports/MacRelauncherClient.swift`), and Terminal (`PluginPaneDescriptor.decodePayload`)
- [X] T011 Update `SpitiTests` and plugin test suites for Wave 2 typed boundaries and regenerate `Spiti.xcodeproj` via `xcodegen`

## Phase 3: Wave 3 — Core Mac & iOS Non-Plugin Cleanups (Linux-Safe)
- [X] T012 Extract `apps/ios/Spiti/LocalSettingsStore.swift` (outside `Bridges/`) and `apps/ios/Spiti/Bridges/PathSettingsBridge.swift`, migrate `WorkspaceStore`, `WorkspaceSyncCoordinator`, `PinnedCommand`, and 5 test files
- [X] T013 Move `MacControlHostBridge.swift` and `MacAppCommandServer.swift` into `apps/ios/Spiti/Bridges/`, consolidate all 7 UniFFI JSON methods + `MacHooksService` conformance (deleting `InProcessMacHooksService`, migrating `WorkspacePool.swift:549`), extract `HookWhereClauseCodec.swift` + `HookRuleEditorDraft`, replace dead `import SwiftUI` in `MacHooksSettingsClient.swift`
- [X] T014 Extract `DaemonHookErrorStore.swift`, `CustomSortSubmenuView.swift`, `TodoSortStore.swift`, `MacAppLifecycleHost.swift`, move `NavigationModifierMap` persistence to `CommandPreferencesFile.swift`, move `InlineViewBlockSpec`/`InlineViewResolution`/`InlineViewBlockParser` to `ViewDocument.swift`, convert `TypingPerfProbe.swift` to `Encodable`, and make `SpitiReviewFixtures.makeReviewStore`/`seedScenarioContent` `async throws`
- [X] T015 Regenerate `Spiti.xcodeproj` via `xcodegen` and verify Linux `spiti-search-engine` compatibility + Mac Catalyst / iOS test suites via `tools/test`

## Phase 4: Wave 4 — Structural Guardrails & Final Verification
- [ ] T016 Add all 5 zero-allowlist guardrails (`no-json-codec-in-swiftui`, `no-json-codec-outside-plugin-transports`, `no-spiti-host-import-outside-bridges`, `no-spi-host-transport-outside-bridges`, `no-raw-notes-peer-json-outside-bridges`) to `apps/ios/scripts/check-ios-guardrails.py`, add unit tests in `apps/ios/scripts/test_check_ios_guardrails.py`, and update `AGENTS.md`
- [ ] T017 Run full verification (`check-ios-guardrails.py`, `test_check_ios_guardrails.py`, `check-android-guardrails.py`, `tools/bazelw test //...`, `tools/rust-fmt`, `tools/test`) and mandatory `after_implement` hooks
