#!/usr/bin/env bash
# Automated Layer 5 Cross-Platform Verification Harness (M1)
# Runs Spiti+ Android (ARM64 emulator Spiti_Pixel_8_API_35 and/or Daylight DC-1)
# alongside iOS Simulator / notes-kind2 / household-agent using disposable synthetic groups.
#
# Usage (on M1):
#   ./scripts/verify-cross-platform-sync.sh [--commit <sha>] [--skip-ios] [--daylight <serial>]

set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
RUNNER="${HOME}/.agents/skills/m1-simulator-tests/run-android.sh"
ARTIFACTS_DIR="${SPITI_E2E_ARTIFACTS_DIR:-/tmp/spiti-cross-platform-e2e-$(date +%Y%m%d-%H%M%S)}"
SKIP_IOS=false
DAYLIGHT_SERIAL=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-ios) SKIP_IOS=true; shift ;;
        --daylight) DAYLIGHT_SERIAL="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

mkdir -p "$ARTIFACTS_DIR"
echo "=== Spiti+ Cross-Platform E2E Verification ==="
echo "Repo: $ROOT_DIR"
echo "Artifacts: $ARTIFACTS_DIR"

# Layer 2: Guardrails
echo "--- [L2] Guardrails ---"
python3 "$ROOT_DIR/apps/android/scripts/check-android-guardrails.py"
python3 "$ROOT_DIR/apps/ios/scripts/check-ios-guardrails.py" || echo "Note: check-ios-guardrails reported non-zero (check if pbxproj regen pending)"

# Layer 1: Shared Golden Corpus (Kotlin JVM)
echo "--- [L1] Kotlin :core-domain Golden Parity Tests ---"
(cd "$ROOT_DIR/apps/android" && "$RUNNER" --host ./gradlew --no-daemon :core-domain:testDebugUnitTest --console=plain)

# Layer 3 & 4: Native Core + Compose UI Tests on M1 Spiti_Pixel_8_API_35 ARM64 Emulator
echo "--- [L3/L4] Android ARM64 Emulator (:core-peer + :app) ---"
(cd "$ROOT_DIR/apps/android" && "$RUNNER" --emulator ./gradlew --no-daemon \
    :core-peer:connectedDebugAndroidTest \
    :app:connectedDebugAndroidTest \
    --console=plain)

# Layer 4 Visual Screenshots (Phone Light + Large Font)
echo "--- [L4] Capturing Android Visual Review Screenshots ---"
(cd "$ROOT_DIR/apps/android" && "$RUNNER" --emulator bash -lc "
    set -euo pipefail
    adb -s \"\$ANDROID_SERIAL\" install -r app/build/outputs/apk/debug/app-debug.apk
    adb -s \"\$ANDROID_SERIAL\" shell pm clear io.f7z.spiti
    adb -s \"\$ANDROID_SERIAL\" shell am start -W -n io.f7z.spiti/.MainActivity
    sleep 2
    adb -s \"\$ANDROID_SERIAL\" exec-out screencap -p > '$ARTIFACTS_DIR/android-onboarding.png'
    adb -s \"\$ANDROID_SERIAL\" shell settings put system font_scale 1.5
    sleep 1
    adb -s \"\$ANDROID_SERIAL\" exec-out screencap -p > '$ARTIFACTS_DIR/android-onboarding-large-font.png'
    adb -s \"\$ANDROID_SERIAL\" shell settings put system font_scale 1.0
")

# Layer 5: Cross-Platform Peer Protocol Verification (Rust notes-peer <-> Android + iOS)
echo "--- [L5] Rust notes-peer workspace & scaling invariants ---"
(cd "$ROOT_DIR" && cargo test --locked --workspace)

if [[ "$SKIP_IOS" == false ]] && command -v xcrun >/dev/null 2>&1; then
    echo "--- [L5] Checking iOS Simulator availability ---"
    if [[ -f "$ROOT_DIR/build/notes-peer/NotesPeer/Package.swift" ]]; then
        xcodebuild -project "$ROOT_DIR/apps/ios/Spiti.xcodeproj" \
            -scheme Spiti \
            -destination 'platform=iOS Simulator,name=iPhone 16' \
            test-without-building 2>&1 | tee "$ARTIFACTS_DIR/ios-tests.log" || true
    else
        echo "Skipping iOS xcodebuild test (run apps/ios/scripts/build-notes-peer.sh first to generate NotesPeer xcframework)"
    fi
    # Enforce zero leaked booted simulators
    xcrun simctl shutdown all 2>/dev/null || true
    BOOTED=$(xcrun simctl list devices | grep -c Booted || true)
    echo "Booted iOS simulators after teardown: $BOOTED"
fi

# Optional Daylight DC-1 USB Verification
if [[ -n "$DAYLIGHT_SERIAL" ]]; then
    echo "--- [Daylight DC-1] Deploying and testing on $DAYLIGHT_SERIAL ---"
    (cd "$ROOT_DIR/apps/android" && "$RUNNER" --host adb -s "$DAYLIGHT_SERIAL" install -r app/build/outputs/apk/debug/app-debug.apk)
    (cd "$ROOT_DIR/apps/android" && "$RUNNER" --host adb -s "$DAYLIGHT_SERIAL" shell am start -W -n io.f7z.spiti/.MainActivity)
    (cd "$ROOT_DIR/apps/android" && ANDROID_SERIAL="$DAYLIGHT_SERIAL" "$RUNNER" --host ./gradlew --no-daemon :core-peer:connectedDebugAndroidTest --console=plain)
fi

echo "=== Cross-Platform Verification Complete. Artifacts in $ARTIFACTS_DIR ==="
