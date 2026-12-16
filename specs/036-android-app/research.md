# Research: Compatible Android App (Spiti+)

**Feature**: `036-android-app` | **Date**: 2026-12-14

## 1. Android UI & App Stack

- **Decision**: Native Kotlin + Jetpack Compose (Material 3) in `apps/android/` with Gradle Kotlin DSL (`minSdk = 29` / Android 10, `targetSdk = 35` / `compileSdk = 35`, Kotlin 2.x, Coroutines + StateFlow).
- **Rationale**:
  - Spiti+ relies heavily on rich text/segmented Markdown editing, IME-aware formatting toolbars, gesture-driven drawers, drag-and-drop checklist reordering, 24-hour calendar timeline drag creation, and native pickers (Photo Picker, Contacts, CameraX). Native Compose gives direct control over IME insets, `BasicTextField` / `TextFieldState`, `ModalNavigationDrawer` / `PermanentNavigationDrawer`, and native lifecycle hooks without cross-platform bridge friction.
  - Matches how `apps/ios/` is built natively in SwiftUI/UIKit on top of the shared Rust `crates/notes-peer` core, keeping both clients thin and idiomatic for their platforms.
  - The local development machine already has JDK 17, Gradle 9.5.1, Android SDK (`$ANDROID_HOME`), `adb`, `sdkmanager`, `cargo-ndk`, `uniffi-bindgen`, and Rust targets `aarch64-linux-android` + `x86_64-linux-android` installed.
- **Alternatives considered**:
  - *Flutter / React Native*: Adds a second runtime and foreign text-editing stack, complicates UniFFI native library integration, and fights platform IME/accessibility conventions.
  - *Kotlin Multiplatform (KMP)*: Unnecessary because iOS already exists in Swift and the shared core is already Rust (`crates/notes-peer`).

## 2. Shared Rust Core Integration (`crates/notes-peer` via UniFFI)

- **Decision**: Reuse `crates/notes-peer` directly via its existing **UniFFI 0.32.2** proc-macro bindings by generating Kotlin bindings (`--language kotlin`) and compiling `libnotes_peer.so` for `arm64-v8a` (`aarch64-linux-android`) and `x86_64` (`x86_64-linux-android`, for emulators) using `cargo-ndk`.
- **Rationale**:
  - Code inspection confirmed `crates/notes-peer` has **zero Apple-specific code** (`#[cfg(target_os = "ios")]`, `objc`, or Apple frameworks do not exist in the crate).
  - The entire P2P transport (Iroh 1.6.0 QUIC + Ed25519), CRDT sync (Loro 1.20.0 + `loro-protocol`), SQLite checkpoint store (`rusqlite` bundled), group membership/invites, multi-device pairing (`DevicePairingHost` / `pair_with_device`), live presence, and Household Agent Ed25519 signing (`sign_agent_auth`) are already exported through UniFFI.
- **Building `cdylib` (`libnotes_peer.so`) for Android**: `crates/notes-peer/Cargo.toml` currently declares `crate-type = ["rlib", "staticlib"]`, and `cargo ndk build` rejects `--crate-type`. Add `"cdylib"` to `crates/notes-peer/Cargo.toml` (or invoke `cargo ndk ... rustc --lib --crate-type cdylib`) and filter `jniLibs/<abi>/` to package **only** `libnotes_peer.so` (discarding extraneous `libiroh-*.so` / `libiroh_relay-*.so` files that `cargo-ndk` copies into the output directory even though `libnotes_peer.so` does not `NEED` them). Use `apps/android/scripts/build-notes-peer.sh` mirroring `apps/ios/scripts/build-notes-peer.sh`, plus `net.java.dev.jna:jna:<version>@aar` in Gradle.
- **Alternatives considered**:
  - *Reimplementing Iroh + Loro in Kotlin*: High risk of subtle CRDT/wire incompatibility and massive maintenance burden.
  - *Manual JNI wrapper*: Redundant because UniFFI 0.32.2 already generates type-safe Kotlin bindings (including `suspend` functions for `#[uniffi::export(async_runtime = "tokio")]`) from the exact same Rust proc-macros used by Swift.

## 3. Android-Specific Rust Cross-Compilation Risks

- **Decision**: Verify three Linux/Android-specific behaviors in Phase 1 / scaffold before building UI:
  1. `cdylib` packaging & JNA loading (`libnotes_peer.so` under `jniLibs/arm64-v8a/` and `jniLibs/x86_64/`).
  2. `rusqlite` (`features = ["bundled"]`) compilation with Android NDK `clang` via `cargo-ndk` (requires NDK installed in `$ANDROID_HOME/ndk/`).
  3. `iroh = "=1.6.0"` (`n0-dns-resolver 0.1.2`) DNS resolution on Android (`crates/notes-peer/src/transport.rs`): on Android, `n0-dns-resolver` does **not** read `/etc/resolv.conf`; it queries Android `ConnectivityManager.getDnsServers()` via `ndk_context::android_context()` over JNI, which panics (and falls back to public resolvers via `catch_unwind` unless `panic = "abort"`, missing Wi-Fi/VPN DNS) unless `ndk_context` / `iroh::dns::install_android_jni_context` is initialized via `JNI_OnLoad` or an explicit Android DNS config is set in `transport.rs`. Wire JNI context initialization in `crates/notes-peer` (or `core-peer`) during the Phase 1 spike and verify DNS on emulator and device.
  4. `rustix::fs::renameat_with(..., RenameFlags::EXCHANGE)` in `crates/notes-peer/src/markdown.rs`: keep all workspace files inside Android app-private `context.filesDir` (ext4/f2fs, supports `renameat2`) and use `LocalNotes::open(state_path)` (no external SAF/FUSE folder projection).
- **Rationale**: Catching NDK, DNS, and filesystem edge cases in the very first runnable spike prevents late surprises when integrating live sync.
- **Alternatives considered**:
  - *Exposing external SAF folder sync on Android*: Like iPhone (vs Mac Catalyst), mobile Android should use app-private storage; SAF/FUSE does not support atomic `renameat2(RENAME_EXCHANGE)`.

## 4. Ownership of Markdown, Frontmatter & View Domain Logic

- **Decision**: Implement the Markdown/frontmatter/segmented-editor/hashtags/saved-views/todos/calendar/contacts/agent-HTTP domain logic in a pure, Android-framework-free Kotlin module (`apps/android/core-domain`, JVM-testable without an emulator), validated against **shared cross-platform golden test fixtures** derived from `apps/ios/SpitiTests/`.
- **Rationale**:
  - Constitution Principle III ("Clear App Ownership"): *"Use the simplest design that delivers the workflow. Extract shared code when multiple apps have a demonstrated need."*
  - Today, ~15 Swift files (`NoteDocument.swift`, `NoteMarkdown.swift`, `SegmentedDocumentCodec.swift`, `WorkspaceIndex.swift`, `LayeredSettings.swift`, `SavedViewEvaluator.swift`, `TodosModel.swift`, `CalendarModel.swift`, `SeenChangeStore.swift`, `AgentClient.swift`, etc.) own the Markdown/view logic and have ~10k LOC of passing XCTests. Rewriting all of them into Rust first would block Android delivery and introduce regression risk to the shipping iOS app.
  - A pure Kotlin `:core:domain` module keeps business logic completely decoupled from Android/Compose (Boundary Discipline), runs unit tests in milliseconds on JVM, and proves byte-for-byte / semantic parity against shared JSON/Markdown fixtures. Individual pure parsers (e.g., `WorkspaceHashtags` or YAML frontmatter) can be lifted into Rust later if drift ever appears.
- **Alternatives considered**:
  - *Immediate extraction of all Markdown/view logic into a new Rust crate*: High upfront churn on iOS before Android even boots; slower iteration for UI-coupled editor state (`SegmentedEditorSession`).
  - *Mixing parsing into Compose ViewModels*: Violates Boundary Discipline and prevents fast JVM parity testing.

## 5. Async Sync & Presence Cancellation Contract

- **Decision**: Mirror iOS's `WorkspaceSyncCoordinator` lifecycle in a coroutine-backed `WorkspaceSyncCoordinator` bound to `ProcessLifecycleOwner` (foreground/background):
  - Foreground starts `startSync()` + `startPresence()` and two long-lived coroutines looping `waitForSyncChange(after)` and `waitForPresenceChange(after)`.
  - Every `waitForSyncChange` / `waitForPresenceChange` call wraps cancellation so `CancellationException` immediately invokes `notes.interruptSyncWait()` / `notes.interruptPresenceWait()`.
  - Background cancels both loops and serializes `notes.pause()`.
- **Rationale**: UniFFI async calls suspended inside Tokio do not cancel automatically when a Kotlin coroutine is cancelled; without explicit `interrupt*Wait()`, backgrounding leaks blocked Tokio tasks and stalls `pause()`.
- **Alternatives considered**:
  - *Polling `syncSnapshot()` on a timer*: Adds latency and battery drain, and diverges from iOS's event-driven design.
  - *Foreground service / WorkManager background sync*: Not used on iOS (Spiti+ is active-foreground sync); unnecessary complexity and battery/notification noise for v1.

## 6. Local Storage, Security & Multi-Device Identity

- **Decision**:
  - Store Rust `workspace.sqlite` and per-group local JSON files (`seen-versions.json`, `personal-views.json`, `recent-searches.json`) and app-level files (`device-identity.json`, `groups.json`, `profile.json`, `profile-avatar.jpg`, `local-settings.json`) inside `context.filesDir/spiti/` (protected by Android File-Based Encryption).
  - Set `android:allowBackup="false"` and exclude `spiti/` in `data_extraction_rules.xml` so Ed25519 keys in `workspace.sqlite` never leak to cloud backups.
  - Store per-group agent toggle and endpoint URL in Jetpack DataStore (Preferences), matching iOS `UserDefaults` semantics.
  - Set `device_class` to `"android"` (or `"android-tablet"` on >=600dp smallest width) in `device-identity.json`, and add `"android"` / `"android-tablet"` icon mapping in both Android and iOS (`DeviceIdentity.swift`) so linked devices display accurate icons on both platforms.
- **Rationale**: Matches iOS's exact security and storage architecture (no Keychain/Keystore split for `endpoint_key`, because `notes-peer` owns `endpoint_key` inside `workspace.sqlite`).
- **Alternatives considered**:
  - *Migrating `endpoint_key` out of SQLite into Android Keystore*: Requires changing `crates/notes-peer`'s storage schema across all platforms with no practical benefit over Android FBE + `allowBackup="false"`.

## 7. Platform Integrations (Contacts, Photos, QR, Deep Links, Calendar, Agent HTTP)

- **Decision**:
  - **Contacts import**: `ActivityResultContracts.PickContact()` + `ContentResolver` query of `ContactsContract` (mapped to `type: contact` frontmatter + bullet notes identically to `ContactImporter.swift`).
  - **Photos / Camera**: Android Photo Picker (`ActivityResultContracts.PickVisualMedia(ImageOnly)`) + `ActivityResultContracts.TakePicture` via `FileProvider`, downscaled to JPEG (`maxDimension = 1600`, `maxBytes = 900_000`) at `assets/yyyyMMdd-<8hex>.jpg`. Avatars cropped square (`256px`, `maxBytes = 120_000`, hard limit `128 KiB`).
  - **QR scan & generate**: CameraX + ML Kit Barcode Scanning (bundled `barcode-scanning` so it works offline without Play Services download issues) for scanning; ZXing `core` for QR bitmap generation.
  - **Deep links & App Links**: Intent filters for custom scheme `spiti://` (`invite`, `pair`, `note`) and HTTPS App Links (`https://notes.f7z.io/invite`, `https://notes.f7z.io/pair`), with `/.well-known/assetlinks.json` documented as a deployment prerequisite.
  - **Calendar export**: Generate RFC 5545 `.ics` identical to `AppleCalendarMirror.swift` and share via `Intent.ACTION_SEND` + `FileProvider` (no mandatory OS Calendar mirroring in v1; optional follow-up via `CalendarContract`).
  - **Household Agent HTTP + SSE**: OkHttp 4.x + `okhttp-sse` with `kotlinx.serialization` JSON, signing requests with `peer.signAgentAuth(canonicalPayload)` using the exact `spiti-agent-v1` header/payload contract.
  - **YAML frontmatter**: SnakeYAML Engine (or `kaml` / minimal line-preserving YAML parser matching `NoteDocument.swift`'s exact line-preservation rules so untouched frontmatter lines never reformat).
- **Rationale**: Uses standard, well-supported, offline-capable Android libraries with minimal permissions and exact format parity with iOS.
- **Alternatives considered**:
  - *Play Services unbundled ML Kit*: Fails on devices without Play Services or offline first run.
  - *Ktor client*: Viable, but OkHttp + `okhttp-sse` is lighter, battle-tested on Android, and handles SSE reconnection (`Last-Event-ID`) cleanly.

## 8. Local Machine Tooling & Backend Deploy Prerequisites

- **Local Android SDK**: On this machine, `$ANDROID_HOME` (`/Users/pablofernandez/Library/Android/sdk`) is a broken symlink to an unmounted `/Volumes/Backup/...` drive, while a working SDK (`platforms;android-34,35`, `build-tools;34.0.0,35.0.0`, `ndk;27.2.12479018`, `emulator`) is already installed at `/opt/homebrew/share/android-commandlinetools`. `build-notes-peer.sh` and `quickstart.md` must prefer a valid `$ANDROID_HOME` and fall back to `/opt/homebrew/share/android-commandlinetools` (failing fast if `$ANDROID_HOME` is a broken symlink).
- **Backend Deploy Prerequisites (`apps/backend/deploy/`)**: Checked-in `notes.f7z.io.caddy` currently handles only `/invite`, `/invite.js`, and `/.well-known/apple-app-site-association`, returning `404` for `/pair`, `/.well-known/assetlinks.json`, and `/agent/*`; `invite.js` only matches `#peer.` tokens. Serving Android App Links, web fallback for `/pair`, and `https://notes.f7z.io/agent` requires updating `notes.f7z.io.caddy` (stripping `/agent` before proxying to `household-agent` on `127.0.0.1:3420`) and `apps/backend/deploy/invite/`.
