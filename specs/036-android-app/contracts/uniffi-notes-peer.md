# Contract: `notes-peer` UniFFI Kotlin Binding & Native Build

**Feature**: `036-android-app` | **Producer**: `crates/notes-peer` | **Consumer**: `apps/android/core-peer`

## 1. Native Build & Packaging Contract

The build script `apps/android/scripts/build-notes-peer.sh` MUST produce:

1. **Android JNI Shared Libraries** via `cargo-ndk`:
   - Add `"cdylib"` to `crates/notes-peer/Cargo.toml` (`crate-type = ["rlib", "staticlib", "cdylib"]`) and run `cargo ndk -t arm64-v8a -t x86_64 -P 29 -o <tmp_jni_dir> build --release --locked -p notes-peer --lib` (do NOT pass `--crate-type` to `cargo ndk build`, which rejects it).
   - Copy **only** `libnotes_peer.so` from `<tmp_jni_dir>/<abi>/` into `apps/android/core-peer/src/main/jniLibs/<abi>/libnotes_peer.so` (discarding extraneous `libiroh-*.so` / `libiroh_relay-*.so` files that `cargo-ndk` emits even though `libnotes_peer.so` does not `NEED` them).
   - Resolve `ANDROID_HOME` with fallback to `/opt/homebrew/share/android-commandlinetools` if `$ANDROID_HOME` is unset or a broken symlink.
2. **Generated Kotlin UniFFI Bindings** via the workspace bindgen binary (`uniffi 0.32.2`):
   - Host metadata dylib: `cargo rustc --locked -p notes-peer --lib --crate-type cdylib`
   - Bindgen command:
     ```bash
     cargo run --locked -p notes-peer --features bindgen --bin notes-peer-bindgen -- \
       generate target/debug/libnotes_peer.dylib \
       --library --language kotlin \
       --out-dir apps/android/core-peer/build/generated/uniffi/main/kotlin
     ```
3. **Gradle Runtime Dependency**:
   - `net.java.dev.jna:jna:5.15.0@aar` (or version matched to UniFFI 0.32.2)
   - `org.jetbrains.kotlinx:kotlinx-coroutines-core`

## 2. Exported Kotlin API Surface

All types, errors, top-level functions, and object methods are generated directly from `crates/notes-peer/src/{ffi,group_mobile,presence,pairing}.rs`:

- **Error enum**: `WorkspaceException` (`Open`, `Read`, `Save`, `InvalidInvite`, `ApprovalRequired`, `Unavailable`)
- **Top-level functions**:
  - `inspectInvite(token: String): PeerInviteInfo?`
  - `normalizeNotePath(path: String): String?`
  - `normalizeAssetPath(path: String): String?`
  - `linkedDevicesAtStatePath(statePath: String): List<PeerDevice>`
  - `removeDeviceAtStatePath(statePath: String, deviceId: String?, endpoint: String?): Boolean` (pass `null`—never `""`—for the omitted identifier, or `Uuid::parse_str` fails with `WorkspaceException.Save`)
  - `isValidPairingToken(token: String): Boolean`
  - `suspend fun pairWithDevice(token: String, deviceId: String, deviceName: String, deviceClass: String?, existingGroupIds: List<String>, localFixture: Boolean): PairingTransferResult`
- **`LocalNotes` object**:
  - Factory: `LocalNotes.open(path: String)` (primary mobile entry point; `openWithFolder` reserved for desktop/tests)
  - Sync & lifecycle: `suspend startSync()`, `suspend synchronize()`, `syncSnapshot()`, `suspend waitForSyncChange(after: ULong)`, `interruptSyncWait()`, `nudgeSync()`, `noteDownload()`, `suspend pause()`
  - Presence: `suspend startPresence()`, `setOpenNote(path: String?, name: String, editing: Boolean, selectionStart: UInt?, selectionEnd: UInt?)`, `updatePresenceSelection(start: UInt?, end: UInt?)`, `suspend waitForPresenceChange(after: ULong)`, `interruptPresenceWait()`, `collaborators()`
  - Notes & assets: `notes()`, `saveNote(path, markdown)`, `restoreNote(path, markdown)`, `saveNoteWithAgentSession(path, markdown, sessionId, sessionTitle: String?)`, `noteChanges(path)`, `saveLinkedNote(...)`, `applyWorkspaceChanges(writes, deletes)`, `assets()`, `readAsset(path)`, `saveAsset(path, bytes)`
  - Group, roster, settings & auth: `groupId()`, `groupName()`, `renameGroup(name)`, `createGroup(name, displayName, localFixture)`, `suspend enroll(token, localFixture)`, `enrollPaired(...)`, `issueInvite(name)`, `roster()`, `setDisplayName(name)`, `setAvatar(bytes: ByteArray?)`, `removeMember(personId)`, `setDeviceMetadata(deviceId, deviceName, deviceClass: String?)`, `linkedDevices()`, `removeDevice(deviceId: String?, endpoint: String?)`, `autoHideProperties()`, `setAutoHideProperties(keys)`, `pathSettings()`, `setPathSettings(path, settingsJson: String?)`, `endpointId()`, `signAgentAuth(payload)`
- **`DevicePairingHost` object**:
  - `suspend DevicePairingHost.start(activeGroup, inactiveStatePaths, displayName, avatar, localFixture)`
  - `pairingToken(): String`, `cancel()`, `suspend waitForPairing(): String`

## 3. Mandatory Cancellation & Threading Contract

1. **Never block the Android Main thread**: All synchronous `LocalNotes` calls (`notes()`, `saveNote()`, `assets()`, `noteChanges()`, `readAsset()`, `saveAsset()`) MUST run on `Dispatchers.IO`.
2. **Interrupt-on-cancellation for long polls**: Every coroutine awaiting `waitForSyncChange(after)` or `waitForPresenceChange(after)` MUST invoke `interruptSyncWait()` / `interruptPresenceWait()` on cancellation (e.g., via `try { ... } finally { if (!isActive) notes.interruptSyncWait() }` or a cancellation hook) before calling `notes.pause()`.
3. **Serialized Pause**: Foreground/background transitions MUST serialize `pause()` against `startSync()` / `startPresence()` via a `Mutex` so two lifecycle transitions never race.
4. **Device Class Metadata**: Immediately after opening or enrolling a group, call `setDeviceMetadata(deviceId, deviceName, deviceClass)` using the persisted `device-identity.json`.

## 4. Android Platform Verification Gate

Before UI work depends on `core-peer`, an instrumented test (`NotesPeerAndroidInstrumentedTest`) MUST prove on an Android emulator/device:
- `libnotes_peer.so` loads via JNA without `UnsatisfiedLinkError`.
- Two `LocalNotes` instances in app-private `context.filesDir` create a group, issue an invite, enroll via loopback, sync a note + binary asset, exchange presence, and pair a second device via `DevicePairingHost` + `pairWithDevice`.
- Real Iroh relay DNS resolution succeeds cleanly on Android with `ndk_context` / `iroh::dns::install_android_jni_context` initialized (or explicit Android DNS config in `crates/notes-peer/src/transport.rs`), without panicking inside `n0-dns-resolver`.
