---
name: android-parity
description: Reconcile Spiti+ Android parity with iOS and Mac, adapt features to idiomatic Material 3 across phone and tablet, verify on M1 emulator and physical devices with screenshots, and ship a Universal APK plus changelog to Telegram Saved Messages. Use when Pablo asks to catch Android up, run an Android parity pass, or deliver an Android build.
---

# Spiti+ Android parity

Bring `apps/android` up to behavioral parity with `apps/ios` and `crates/notes-peer` using native Android patterns, real device verification, and dogfooding delivery.

## 1. Audit incremental drift

1. Fetch the latest lead branch before auditing:
   ```sh
   git fetch origin master
   ```
2. Run the drift report from the recorded high-water mark in `apps/android/parity-state.json`:
   ```sh
   python3 apps/android/scripts/parity-drift.py --target origin/master
   ```
3. Cross-check the drift against three sources:
   - Changed specs under `specs/` listed by the script.
   - Recent product decisions and intent via the `digdig` skill (`~/.agents/skills/digdig/SKILL.md`).
   - Open or recently completed Spiti+ work notes under `projects/spiti/work` via `spiti` (`-g personal`).
4. Group the drift into work items and classify each item into one of four buckets:
   - `push-to-rust`: shared data/storage invariants (Loro schemas, path rules, metadata, filters, view resolution) where cross-client divergence causes data corruption or silent drift. Be pragmatic, not dogmatic—treat Rust vs. native Swift/Kotlin like a denormalization tradeoff: if reimplementing small or interaction-heavy logic (e.g. editor typing helpers, auto-pairing, focus/gesture heuristics) natively in Swift and Kotlin yields better performance, less FFI/architectural bloat, or more idiomatic UX, keep it native (`android-parity`) instead of forcing it across the Rust boundary.
   - `android-parity`: user-facing capability or contract change needed in `apps/android`.
   - `subtractive`: deleted features, renamed terms, or retired subsystems on iOS that must also be deleted or renamed on Android.
   - `intentional-divergence`: desktop-only or Apple-only chrome (for example Mac split panes). Record it under `capabilities` in `apps/android/parity-state.json` so later runs skip it.

## 2. Plan and implement idiomatically

For each `push-to-rust`, `android-parity`, or `subtractive` work item:

1. Create or reuse a focal work note under `projects/spiti/work/<slug>` following `~/.agents/skills/review-docs/SKILL.md`.
2. Run the adaptive delivery intake workflow in `.specify/workflows/spiti-delivery/README.md`:
   ```sh
   export SPECKIT_INTEGRATION_CODEX_EXTRA_ARGS='--sandbox read-only'
   specify workflow run spiti-delivery --input group=personal --input task=projects/spiti/work/<slug>
   python3 .specify/workflows/spiti-delivery/intake.py brief <RUN_ID>
   ```
3. Run Spec Kit (`speckit-specify` when a new spec is needed, then `speckit-plan`, `speckit-tasks`, and `speckit-implement`).
4. Separate the shared behavioral contract from Android platform adaptations in every plan:
   - **Conformance contract.** Loro document schemas, frontmatter and property round-tripping, filter grammar, sync convergence, and archive or lock invariants must match iOS and `crates/notes-peer` verbatim.
   - **Platform adaptations.** Use Material 3 components, top and bottom app bars, navigation rails, modal bottom sheets, Predictive Back, Android `Intent` and `ContactsContract` system pickers, and Compose focus handling. Never clone iOS navigation bars, sheets, or swipe chrome.
   - **Window size classes and canonical layouts.** Design every changed screen for both `Compact` width (Pixel phone) and `Expanded` width (Daylight DC-1 tablet) using Material 3 canonical layouts (`List-Detail`, `Supporting Pane`, `Feed`).
   - **Daylight DC-1 legibility.** DC-1 has a monochrome reflective Live Paper display. Never rely on color alone for status, selection, or dividers, and verify contrast in light appearance.

## 3. Verify for real on M1

Run all Android builds, JVM tests, instrumented tests, and USB installs on M1 using `~/.agents/skills/m1-simulator-tests/SKILL.md`.

1. Run local static guardrails before pushing to M1:
   ```sh
   python3 apps/android/scripts/check-android-guardrails.py
   ```
2. Push your branch to `origin`. On M1, fetch that branch using `~/Work/household` and create the worktree in `/private/tmp`. Set `branch` to the pushed branch name and `revision` to the full commit hash before running these commands:
   ```sh
   git -C "$HOME/Work/household" fetch origin "refs/heads/$branch"
   worktree=$(mktemp -d /private/tmp/spiti-android.XXXXXX)
   git -C "$HOME/Work/household" worktree add --detach "$worktree" "$revision"
   cd "$worktree"
   ```
   Keep native and Gradle outputs in that worktree or in caches outside the mirrored `~/Work` tree. Copy the logs, test reports, screenshots, and delivery APK to their retained destinations before cleanup.
3. If `crates/notes-peer` changed, rebuild `libnotes_peer.so` (`arm64-v8a,x86_64`) and Kotlin UniFFI bindings on M1:
   ```sh
   apps/android/scripts/build-notes-peer.sh
   ```
4. Build and run unit plus instrumented tests on M1's `Spiti_Pixel_8_API_35` emulator with a monotonic `versionCode` so sideloads upgrade in place without wiping local data:
   ```sh
   VCODE=$(git rev-list --count HEAD)
   runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
   "$runner" --host ./gradlew --no-daemon -PspitiVersionCode="$VCODE" assembleDebug testDebugUnitTest
   "$runner" --emulator ./gradlew --no-daemon -PspitiVersionCode="$VCODE" connectedDebugAndroidTest
   ```
5. For any item that writes Loro documents, views, or metadata, run a cross-client differential check confirming edits round-trip cleanly between iOS and Android without dropping unknown keys or concurrent changes.
6. Capture real screenshots of the changed screens from the emulator or attached physical device (`adb exec-out screencap -p > screen.png`) at both `Compact` and `Expanded` widths. Attach those screenshots to the Spiti+ delivery note under `projects/spiti/work/<slug>` as user-facing proof. Never substitute commit hashes or test counts for visual proof.
7. Check attached USB devices on M1 (`"$runner" --host adb devices -l`). If Pablo's Pixel or Daylight DC-1 is attached and authorized, install the built Universal APK directly (`adb -s "$serial" install -r app/build/outputs/apk/debug/app-debug.apk`), launch the app, and verify the changed flow on hardware.

## 4. Distribute APK and advance the watermark

1. One Universal APK covers both devices. `apps/android/scripts/build-notes-peer.sh` bundles `arm64-v8a` and `x86_64` into `apps/android/app/build/outputs/apk/debug/app-debug.apk`, so Pablo's Pixel and Daylight DC-1 install the exact same APK.
2. Copy the verified APK from M1 to M3:
   ```sh
   scp m1:"<m1-worktree>/apps/android/app/build/outputs/apk/debug/app-debug.apk" /tmp/spiti-android-"$(git rev-parse --short HEAD)".apk
   ```
3. Upload the APK to Pablo's Telegram Saved Messages from M3 using `/opt/homebrew/bin/tg` (omitting `--peer` sends to Saved Messages) with a concise bullet-point changelog (3 to 6 user-facing bullets, no commit hashes or internal chores):
   ```sh
   tg upload \
     --message "Spiti+ Android update:
   - <user-facing change 1>
   - <user-facing change 2>" \
     /tmp/spiti-android-"$(git rev-parse --short HEAD)".apk
   ```
4. Update `apps/android/parity-state.json` with any new `capabilities` entries and advance the high-water mark to the verified `master` commit:
   ```sh
   python3 apps/android/scripts/parity-drift.py --advance origin/master --note "Parity wave <date>: <short summary>"
   ```
5. Land the verified work and updated `parity-state.json` on `master` cleanly (leaving `/Users/pablofernandez/Work/household` on `master == origin/master`) and remove any disposable M1 worktree.

## Anti-patterns

- **Never dogmatically force everything into `crates/notes-peer`.** Reimplementing logic in Swift and Kotlin is the right tradeoff when it gives better performance (avoiding FFI chatter on hot paths like keystrokes), less architectural bloat, or more native/idiomatic UX. Reserve `push-to-rust` for logic whose divergence would break shared data contracts or create ongoing drift cost that outweighs the FFI/abstraction cost.
- **Never re-audit from scratch** when `apps/android/parity-state.json` has a valid `high_water_mark`.
- **Never skip subtractive changes.** Deletions and renames on iOS leave dead code on Android if you only scan for new features.
- **Never build separate APKs for Pixel and Daylight DC-1** unless ABI splits are explicitly requested.
- **Never claim delivery without real screenshots in the Spiti+ note** and a verified Telegram Saved Messages upload (or an explicit blocker if M1 or `tg` is unavailable).
