# Implementation Plan: Compatible Android App (Spiti+)

**Branch**: `036-android-app` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/036-android-app/spec.md`

## Summary

Build a native Kotlin + Jetpack Compose (Material 3) Android app (`apps/android/`) that is 100% protocol-, file-format-, and feature-compatible with Spiti+ on iOS, macOS, and `notes-kind2`. Android reuses `crates/notes-peer` directly via UniFFI 0.32.2 Kotlin bindings and `cargo-ndk` (`libnotes_peer.so` for `arm64-v8a` and `x86_64`), guaranteeing identical Iroh QUIC P2P transport, Ed25519 identity/pairing, Loro CRDT sync, binary assets, presence, and Household Agent signing. All Markdown, frontmatter, segmented-editor, hashtag, saved-view, todo, calendar, contact, and agent-HTTP domain logic lives in a pure, Android-framework-free `:core-domain` Kotlin module verified against golden fixtures mirrored from `apps/ios/SpitiTests/`.

## Technical Context

**Language/Version**: Kotlin 2.3 (JVM 17) + Rust 1.99.1 (Edition 2024, existing `crates/notes-peer`)

**Primary Dependencies**: Jetpack Compose (Material 3), AndroidX Lifecycle / Navigation / DataStore, Kotlinx Coroutines & Serialization, JNA (`net.java.dev.jna:jna@aar`) + UniFFI 0.32.2 Kotlin bindings (`crates/notes-peer`), OkHttp 4 + `okhttp-sse`, Coil (image loading), CameraX + bundled ML Kit Barcode Scanning (QR scan), ZXing Core (QR generation)

**Storage**: Rust-managed `workspace.sqlite` (bundled `rusqlite` WAL) and client-managed JSON files (`device-identity.json`, `groups.json`, `profile.json`, `local-settings.json`, per-group `seen-versions.json`, `personal-views.json`, `recent-searches.json`) inside Android app-private `context.filesDir/spiti/` (`android:allowBackup="false"`), plus Jetpack DataStore for per-group Household Agent preferences

**Testing**: 5-layer verification stack ([contracts/feature-parity-and-verification.md](contracts/feature-parity-and-verification.md)): (1) shared cross-platform golden fixtures in `tests/fixtures/` run by both `SpitiTests` (Swift) and `:core-domain:testDebugUnitTest` (JVM Kotlin), (2) `apps/android/scripts/check-android-guardrails.py` + CI jobs in `.github/workflows/notes-peer.yml`, (3) `:core-peer:connectedDebugAndroidTest` on M1 `Spiti_Pixel_8_API_35` ARM64 emulator, (4) `:app:connectedDebugAndroidTest` + visual screenshot review on M1 emulator and Daylight DC-1 tablet, and (5) automated cross-platform iOS Simulator ↔ Android Emulator ↔ `notes-kind2`/`household-agent` E2E verification (`scripts/verify-cross-platform-sync.sh`) on M1.

**Target Platform**: Android 10+ (`minSdk = 29`, `targetSdk = 35`, `compileSdk = 35`), phones and tablets (`arm64-v8a` devices, `x86_64` + `arm64-v8a` emulators)

**Project Type**: Native mobile app (`apps/android/`) sharing Rust workspace crate (`crates/notes-peer`)

**Performance Goals**: 60 fps scrolling and segmented checklist interaction; <50 ms local workspace index refresh for typical household vaults (<2,000 notes); <200 ms local save-to-Loro commit; non-blocking UI thread for all `notes-peer` FFI calls

**Constraints**: Full offline-first read/write/checklist/search capability; lossless Markdown/YAML round-trip preserving unknown frontmatter and `.settings.json` keys; mandatory `interruptSyncWait()` / `interruptPresenceWait()` on coroutine cancellation; zero cloud backup of private keys; zero silent background Contacts/Photos access

**Scale/Scope**: Full Spiti+ household parity (~15 feature areas: Onboarding, Unified Drawer/Split Shell, Home/Notes Segmented Editor, Frontmatter & Lock/History, Search/Quick Open, Saved Search Views, Todos, Calendar & Event Creation + ICS, Contacts & Import, Photos/Media, Multi-Group & Members/Invites, Multi-Device Pairing & Revocation, Appearance/Layered Settings, Household Agent Chat)

## Constitution Check

*GATE: Evaluated before Phase 0 research and re-checked after Phase 1 design.*

| Principle | Pre-Research Check | Post-Design Check & Enforcement |
| --- | --- | --- |
| **I. Household Control** | Pass — Android enforces existing group membership (`.household.json`), page `lock: true` / `locked_by`, and per-group Household Agent enable/pause controls. | Pass — `NoteDocument` enforces read-only lock in UI/editor; `AgentClient` respects per-group enabled toggle and `423 paused` server state; chat/model output rendered as untrusted Markdown/chips. |
| **II. Privacy by Default** | Pass — App-private storage, zero-permission Photo/Contact pickers, no private bodies in logs. | Pass — `android:allowBackup="false"` + `data_extraction_rules.xml` prevent key backup; `PickVisualMedia` and `PickContact` only run on explicit user action; OkHttp/diagnostic logging redacts `X-Spiti-Signature`, note bodies, and SSE deltas (`contracts/household-agent-api.md`). |
| **III. Clear App Ownership** | Pass — Android owns `apps/android/`, reuses `crates/notes-peer` for sync/CRDT/crypto, keeps Markdown human-readable. | Pass — Pure `:core-domain` module isolates Markdown/view logic from Android UI while reusing `notes-peer` without duplicating Iroh/Loro; all files remain standard human-editable Markdown and `.settings.json`. |
| **IV. Reliable and Reversible Changes** | Pass — Loro CRDT preserves concurrent edits; `note_changes` + `restore_note` provide non-destructive undo; agent messages use `client_message_id` idempotency. | Pass — `SegmentedDocumentCodec` round-trips losslessly; `SavedView` map-keyed `.settings.json` prevents CRDT clobbering; undo banner on todo delete and non-destructive version restore on unlocked notes. |
| **V. Verification on Real Workflows** | Pass — Disposable synthetic groups required for live sync, pairing, revocation, and agent tests. | Pass — `quickstart.md` defines JVM golden fixture tests, instrumented `notes-peer` loopback sync/pairing tests, and end-to-end disposable-group Android ↔ iOS ↔ `notes-kind2` verification. |

## Project Structure

### Documentation (this feature)

```text
specs/036-android-app/
├── spec.md                              # Feature specification & compatibility requirements
├── plan.md                              # This file
├── research.md                          # Phase 0 architectural & tooling decisions
├── data-model.md                        # Phase 1 synced, Markdown/settings, and local entities
├── quickstart.md                        # Phase 1 end-to-end M1/emulator/Daylight validation guide
├── contracts/
│   ├── uniffi-notes-peer.md             # Rust/UniFFI Kotlin binding, build & cancellation contract
│   ├── workspace-file-formats.md        # Markdown, YAML, hashtags, .settings.json, deep links, ICS
│   ├── household-agent-api.md           # Ed25519-signed HTTP + SSE contract
│   └── feature-parity-and-verification.md # 16-area iOS parity matrix & 5-layer verification plan
└── tasks.md                             # Phase 2 output ($speckit-tasks - NOT created by $speckit-plan)
```

### Source Code (repository root)

```text
.github/workflows/
└── notes-peer.yml                       # Add android-guardrails + android-core-and-build CI jobs

tests/fixtures/                          # Shared cross-platform golden corpus (run by BOTH Swift SpitiTests & Kotlin :core-domain)
├── frontmatter/
├── markdown/
├── settings/
├── views/
└── agent/

scripts/
└── verify-cross-platform-sync.sh        # Automated M1 iOS Simulator <-> Android Emulator <-> backend E2E harness

crates/notes-peer/
├── Cargo.toml                           # Add "cdylib" to crate-type for Android libnotes_peer.so
└── src/
    └── transport.rs                     # Initialize Android JNI context (iroh::dns::install_android_jni_context) or explicit Android DNS config

apps/backend/deploy/
├── notes.f7z.io.caddy                   # Serve /.well-known/assetlinks.json, /pair, and /agent/* (stripping /agent)
└── invite/                              # Add .well-known/assetlinks.json and #pair. handling in invite.js

apps/ios/Spiti/
└── DeviceIdentity.swift                 # Minor follow-up: map "android"/"android-tablet" deviceClass icon

apps/android/
├── settings.gradle.kts                  # Modules: :core-peer, :core-domain, :app
├── build.gradle.kts
├── gradle/libs.versions.toml
├── scripts/
│   ├── build-notes-peer.sh              # cargo-ndk (.so for arm64-v8a, x86_64) + uniffi Kotlin bindgen (libnotes_peer.so only)
│   └── check-android-guardrails.py      # Static guardrails mirroring check-ios-guardrails.py
├── core-peer/                           # Thin Android library wrapping UniFFI notes-peer + lifecycle
│   ├── build.gradle.kts
│   └── src/
│       ├── main/
│       │   ├── jniLibs/                 # Generated arm64-v8a & x86_64 libnotes_peer.so (gitignored)
│       │   └── kotlin/io/f7z/spiti/peer/
│       │       ├── WorkspaceSyncCoordinator.kt   # ProcessLifecycleOwner + interrupt-on-cancel loops
│       │       ├── LocalStorageLayout.kt         # filesDir/spiti/ paths, device-identity, groups, profile
│       │       └── DevicePairingClient.kt        # DevicePairingHost / pairWithDevice wrapper
│       └── androidTest/kotlin/io/f7z/spiti/peer/
│           └── NotesPeerAndroidInstrumentedTest.kt
├── core-domain/                         # Pure Kotlin (JVM-testable, zero Android framework deps)
│   ├── build.gradle.kts
│   └── src/
│       ├── main/kotlin/io/f7z/spiti/domain/
│       │   ├── markdown/                # NoteDocument, Frontmatter, WorkspaceDateRange, SegmentedDocumentCodec,
│       │   │                            # NoteMarkdown, WorkspaceHashtags, LiveCollaboration
│       │   ├── workspace/               # WorkspaceIndex, WorkspacePath, WorkspaceScope, SidebarTree,
│       │   │                            # SeenChangeStore, NoteChangesModel, HouseholdRoster
│       │   ├── views/                   # LayeredSettings, SavedViewModels, SavedViewEvaluator,
│       │   │                            # TodosModel, CalendarModel, CalendarEventCreationModel,
│       │   │                            # IcsExporter, ContactRecordMapper, QuickOpenModel
│       │   ├── invites/                 # NotesInviteLinkParser (spiti:// & https://notes.f7z.io/)
│       │   └── agent/                   # AgentAuthSigner, AgentModels, AgentSseParser
│       └── test/
│           ├── resources/fixtures/      # Cross-platform golden fixtures mirrored from apps/ios/SpitiTests
│           └── kotlin/io/f7z/spiti/domain/
└── app/                                 # Jetpack Compose Material 3 Android application
    ├── build.gradle.kts
    └── src/
        ├── main/
        │   ├── AndroidManifest.xml      # allowBackup=false, spiti:// & App Links intent filters, FileProvider
        │   ├── res/xml/                 # data_extraction_rules.xml, file_paths.xml
        │   └── kotlin/io/f7z/spiti/
        │       ├── SpitiApplication.kt
        │       ├── MainActivity.kt      # Edge-to-edge Compose host + deep link router
        │       ├── state/               # WorkspaceStore, AgentStore (DataStore + OkHttp SSE)
        │       ├── ui/
        │       │   ├── theme/           # Material 3 theme + LayeredSettings typography resolver
        │       │   ├── shell/           # Unified drawer (phone) / split pane (tablet), GroupSwitcher, Search
        │       │   ├── onboarding/      # Create/Join group, QR scanner (CameraX+MLKit) & link paste
        │       │   ├── editor/          # SegmentedNoteEditor, Reading/Editing modes, Checklist rows,
        │       │   │                    # IME formatting toolbar, Autocomplete, Properties, Changes, Photos
        │       │   ├── views/           # SavedViewScreen, TodosScreen, CalendarScreen (Month/Week/Agenda),
        │       │   │                    # CalendarEventCreationSheet, ContactsScreen (+ PickContact)
        │       │   ├── agent/           # AgentSessionsScreen, AgentChatScreen (SSE streaming + note chips)
        │       │   └── settings/        # Profile, Groups, Members/Invites QR, Devices/Pairing, Appearance, Properties
        └── androidTest/kotlin/io/f7z/spiti/
```

**Structure Decision**: Three-module Gradle project under `apps/android/` (`:core-peer`, `:core-domain`, `:app`) mirroring the repository's existing `apps/` layout (`apps/ios`, `apps/backend`, `apps/household-agent`). Separating `:core-domain` (pure JVM Kotlin) from `:core-peer` (UniFFI + Android lifecycle) and `:app` (Compose UI) enforces Boundary Discipline, enables sub-second JVM golden-fixture parity tests without an emulator, and isolates native NDK/JNA concerns inside `:core-peer`.

## Phased Delivery & Verification Gates

Work proceeds in verifiable vertical milestones; each milestone must pass its exit gate on M1 (per `m1-simulator-tests`) before starting the next:

- **M0 — Native Core, Guardrails & Golden Corpus**: Add `"cdylib"` + Android JNI DNS init to `crates/notes-peer`, create `apps/android/` scaffold + `build-notes-peer.sh` + `check-android-guardrails.py` + CI jobs + shared `tests/fixtures/` corpus. **Gate**: Layer 2 guardrails pass, Layer 3 `:core-peer:connectedDebugAndroidTest` proves `libnotes_peer.so` sync/assets/presence/pairing on M1 `Spiti_Pixel_8_API_35`.
- **M1 — Pure Domain Parity (`:core-domain`)**: Implement all Markdown, YAML frontmatter, `SegmentedDocumentCodec`, `WorkspaceHashtags`, `.settings.json` `SavedView` Codable AST, Todos, Calendar/ICS, Contacts, `SeenChangeStore`, and `AgentClient` signing/SSE parsers. **Gate**: Layer 1 golden corpus passes identically in BOTH Swift `SpitiTests` and Kotlin `:core-domain:testDebugUnitTest`.
- **M2 — Shell, Onboarding, Groups & Multi-Device Pairing**: Build unified drawer/split-pane shell, Onboarding, QR scan/generate, `spiti://` + App Links routing, Multi-Group switcher, Members/Invites, and `Add Device` pairing/revocation (plus `notes.f7z.io.caddy` & iOS `DeviceIdentity.swift` follow-up). **Gate**: Layer 4 UI tests + Layer 5 **E2E-1 & E2E-6** pass between iOS Simulator and Android Emulator on M1.
- **M3 — Segmented Editor, Frontmatter, Photos, Lock & Changes**: Build Reading/Editing segmented editor, interactive checklists with subtree sinking & `PendingSubNote`, frontmatter properties & inline promotion, Photo Picker/Camera, live presence cursors/highlights, unseen dots, page lock, and `Changes` diff/restore. **Gate**: Layer 4 UI + visual screenshots (light/dark/large-font/IME) + Layer 5 **E2E-2, E2E-3 & E2E-4** pass.
- **M4 — Saved Views, Todos, Calendar, Contacts, Search & Layered Settings**: Build Saved Views (personal + shared), Todos, Calendar (Month/Week/Agenda + 15-min drag creation + `.ics`), Contacts (+ `PickContact`), Quick Open/Search, and Layered Appearance settings. **Gate**: Layer 4 UI tests + Layer 5 **E2E-5** pass.
- **M5 — Household Agent, Daylight DC-1 & Full Sign-Off**: Build Agent sessions/SSE chat with Ed25519 signing, run full `scripts/verify-cross-platform-sync.sh` (**E2E-1 through E2E-8**) on M1 iOS Simulator + `Spiti_Pixel_8_API_35`, and deploy/verify on physical Daylight DC-1 over USB (split-pane tablet layout & high-contrast legibility). **Gate**: All 5 Verification Layers green, side-by-side screenshots reviewed, zero leaked simulators/emulators.

## Complexity Tracking

No Constitution Check violations. Reusing `crates/notes-peer` via UniFFI avoids duplicating Iroh/Loro/SQLite logic, and keeping `:core-domain` in pure Kotlin avoids premature churn on `apps/ios/`.
