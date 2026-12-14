# Quickstart Validation Guide: Spiti+ Android

**Feature**: `036-android-app` | **Date**: 2026-12-14 | **Verification Contract**: [feature-parity-and-verification.md](contracts/feature-parity-and-verification.md)

All Spiti+ Android test builds, JVM tests, ARM64 emulator instrumentation, cross-platform iOS ↔ Android simulator sync runs, and Daylight DC-1 USB deployments run on **M1** (`m1-simulator-tests` skill, coordinated in `#household/android`).

---

## 1. Prerequisites

- **On this Mac (for local editing / Rust checks)**:
  - Rust `1.99.1` (`rust-toolchain.toml`) with `aarch64-linux-android` and `x86_64-linux-android`, plus `cargo-ndk`.
  - Valid `ANDROID_HOME` (e.g., `/opt/homebrew/share/android-commandlinetools` on this Mac — verify `ls -d "$ANDROID_HOME/platforms/android-35"` because `~/Library/Android` may be a broken symlink).
- **On M1 (`ssh -o BatchMode=yes m1`, hostname `M1-laptop.local`)**:
  - Push the exact branch commit to `origin` and check out a disposable worktree under `~/Work/household`.
  - Use M1's runner script: `runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"` (provides M1 SDK/JDK defaults and boots `Spiti_Pixel_8_API_35` ARM64 headlessly with disposable data).

## 2. Build Rust `notes-peer` for Android & Run Guardrails (Layer 2)

```bash
./apps/android/scripts/build-notes-peer.sh
python3 apps/android/scripts/check-android-guardrails.py
```

**Expected outcome**:
- Emits only `libnotes_peer.so` under `apps/android/core-peer/src/main/jniLibs/{arm64-v8a,x86_64}/` (no extraneous `libiroh*.so`).
- Generates Kotlin UniFFI bindings under `apps/android/core-peer/build/generated/uniffi/main/kotlin/`.
- Guardrail script exits `0`.

## 3. Run Shared Golden Corpus & JVM Parity Tests (Layer 1)

On M1 (from `apps/android/`):

```bash
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
"$runner" --host ./gradlew --no-daemon assembleDebug :core-domain:testDebugUnitTest
```

And verify Swift `SpitiTests` passes against the exact same `tests/fixtures/` corpus.

## 4. Run Native Core & Compose UI Instrumentation on M1 Emulator (Layers 3 & 4)

```bash
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
"$runner" --emulator ./gradlew --no-daemon :core-peer:connectedDebugAndroidTest :app:connectedDebugAndroidTest
```

**Expected outcome**:
- Boots `Spiti_Pixel_8_API_35` ARM64 headlessly with disposable state, runs `NotesPeerAndroidInstrumentedTest` (JNA load, SQLite WAL, loopback sync/assets/presence, pairing/revocation, Android JNI DNS) and Compose UI tests (light/dark, `fontScale = 1.5`, IME toolbar), collects Gradle reports + screenshots, and shuts down the emulator cleanly.

## 5. Run Automated Cross-Platform iOS Simulator ↔ Android Emulator E2E (Layer 5)

On M1, with disposable synthetic household group and disposable local `notes-kind2` + `apps/household-agent`:

```bash
./scripts/verify-cross-platform-sync.sh
```

**Expected outcome**:
- Executes **E2E-1 through E2E-8** from [feature-parity-and-verification.md](contracts/feature-parity-and-verification.md): bidirectional `spiti://invite` join, live Markdown/frontmatter/checklist/photo/presence sync, airplane-mode offline merge + `Changes` restore, cross-platform `lock`/`locked_by` + rename safety, shared `SavedView` + timed Calendar event + Contact, bidirectional `spiti://pair` pairing + revocation, and Household Agent SSE streaming + `Agent · <session>` attribution.
- Archives side-by-side iOS + Android screenshots and shuts down all disposable simulators, emulators, and backend processes (`xcrun simctl list devices | grep -c Booted` returns `0`).

## 6. Daylight DC-1 Physical Tablet Verification (over USB on M1)

```bash
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
"$runner" --host adb devices -l
# Set serial from the USB row in state 'device' for the DC-1
"$runner" --host adb -s "$serial" shell getprop ro.product.model
"$runner" --host adb -s "$serial" install -r app/build/outputs/apk/debug/app-debug.apk
"$runner" --host adb -s "$serial" shell am start -W -n io.f7z.spiti/.MainActivity
ANDROID_SERIAL="$serial" "$runner" --host ./gradlew --no-daemon :app:connectedDebugAndroidTest
```

**Expected outcome**:
- App launches into two-pane tablet layout (`device_class = "android-tablet"`), passes instrumentation on the DC-1, and syncs live with an iOS peer in a disposable household group.
