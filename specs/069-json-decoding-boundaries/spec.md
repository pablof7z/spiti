# Feature Specification: JSON Decoding Boundary Consolidation

**Feature Branch**: `069-json-decoding-boundaries`
**Created**: 2026-12-28
**Status**: Ready for Implementation
**Spiti Focal Note**: `/projects/spiti/work/architecture/json-decoding-boundary-violations`

## Goal
Eliminate JSON decoding boundary violations across Spiti+ (iOS, Mac, plugins, and Rust) so every JSON payload is decoded once at the exact module receiving the bytes or crossing an opaque transport/FFI edge, and downstream views and domain code consume only typed models.

## Requirements
- **FR-001 (Single Decode per Boundary)**: Every JSON payload from disk, UserDefaults, Keychain, network/TCP/HTTP, Unix socket, subprocess stdout, or UniFFI is parsed exactly once at the boundary module that owns that transport or file.
- **FR-002 (Zero JSON Codecs in SwiftUI Views)**: No file importing `SwiftUI` may instantiate `JSONDecoder`, `JSONEncoder`, or `JSONSerialization`.
- **FR-003 (Single `SpitiPluginKit` Codec Boundary)**: `SpitiPluginKit/PluginJSONBoundary.swift` owns the single `fileprivate` codec, shared bounded `OpaqueJSONDecodeCache`, typed `PluginHostContext` / `PluginNoteDataHost` protocol requirements, `PluginPaneDescriptor`, and `PluginMountBinding`. Raw wire structs (`PluginArtifactPayload`, `PluginActionResult`, `PluginProviderDelta`, `PluginNoteActionResult`) are deleted.
- **FR-004 (Plugin Transport Isolation)**: Compiled Swift plugins contain zero JSON codecs outside `Sources/*/Transports/` (which may not import `SwiftUI` or `SpitiPluginKit`).
- **FR-005 (Core UniFFI Bridge Isolation & Linux Portability)**: All 5 Swift UniFFI JSON bridges live under `apps/ios/Spiti/Bridges/` (enforced structurally). Linux-symlinked pure Foundation models (`LayeredSettings.swift`, `SortSpec.swift`, `ViewDocument.swift`, `TodosModel.swift`) stay pure Foundation.
- **FR-006 (Rust End-to-End Typed Boundaries)**: Carry `JsonObject` in `spiti-plugin-api` end-to-end across settings/mounts/providers/actions, drop dead `ok: bool` on note & provider actions across Rust/CLI/Swift/Android, type `SearchSnapshot` + `SearchEvalResponse` + `rpc_typed<T>`, and eliminate double-parses in Mosaico, Pad, echo-test, and `spiti-host`.
- **FR-007 (Structural Guardrails)**: Enforce all 5 zero-allowlist rules in `apps/ios/scripts/check-ios-guardrails.py` with regression tests in `apps/ios/scripts/test_check_ios_guardrails.py`.

## Success Criteria
- All 4 implementation waves compile and pass Rust (`tools/bazelw test //...`, `tools/rust-fmt`), Apple (`tools/test`), and guardrail checks (`check-ios-guardrails.py`, `test_check_ios_guardrails.py`).
- Zero `JSONDecoder` / `JSONEncoder` / `JSONSerialization` in SwiftUI-importing files or outside plugin `Transports/`.
- Zero raw `NotesPeer` / `SpitiHost` / `@_spi(SpitiHostTransport)` JSON boundary leaks outside `apps/ios/Spiti/Bridges/` and `SpitiTests`.
