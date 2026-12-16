#!/usr/bin/env bash
# Run the component suites needed before a live Android and iPhone exchange.
set -euo pipefail

root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
artifacts_dir="${SPITI_E2E_ARTIFACTS_DIR:-$(mktemp -d /tmp/spiti-mobile-checks.XXXXXX)}"
ios_device=""
daylight_serial=""

if [[ "$(hostname)" != M1-laptop.local ]]; then
    echo "Run the Android suites on M1-laptop.local." >&2
    exit 2
fi

while (( $# )); do
    case "$1" in
        --ios-device) ios_device="${2:?Pass a disposable iPhone simulator UUID}"; shift 2 ;;
        --daylight) daylight_serial="${2:?Pass the Daylight USB serial}"; shift 2 ;;
        --skip-ios) shift ;;
        *) echo "Usage: $0 [--ios-device UUID] [--daylight SERIAL]" >&2; exit 2 ;;
    esac
done

mkdir -p "$artifacts_dir"
cd "$root"
git rev-parse HEAD | tee "$artifacts_dir/revision.txt"
python3 apps/android/scripts/check-android-guardrails.py
python3 apps/ios/scripts/check-ios-guardrails.py

export PATH="$HOME/.cargo/bin:$PATH"
"$runner" --host apps/android/scripts/build-notes-peer.sh
(
    cd apps/android
    "$runner" --host ./gradlew --no-daemon assembleDebug testDebugUnitTest --console=plain
    "$runner" --emulator ./gradlew --no-daemon connectedDebugAndroidTest --console=plain
) 2>&1 | tee "$artifacts_dir/android.log"

tools/bazelw test //... --test_output=errors 2>&1 | tee "$artifacts_dir/rust.log"

if [[ -n "$ios_device" ]]; then
    apps/ios/scripts/build-notes-peer.sh
    xcodebuild -project apps/ios/Spiti.xcodeproj -scheme Spiti \
        -destination "id=$ios_device" \
        -derivedDataPath "$artifacts_dir/ios-build" \
        -resultBundlePath "$artifacts_dir/ios-fixtures.xcresult" \
        -parallel-testing-enabled NO \
        -only-testing:SpitiTests/CrossPlatformFixturesTests test \
        2>&1 | tee "$artifacts_dir/ios.log"
fi

if [[ -n "$daylight_serial" ]]; then
    model="$("$runner" --host adb -s "$daylight_serial" shell getprop ro.product.model | tr -d '\r')"
    case "$model" in
        DC_1|"Daylight DC-1") ;;
        *) echo "Expected a Daylight DC-1 for $daylight_serial, got $model." >&2; exit 2 ;;
    esac
    "$runner" --host adb -s "$daylight_serial" shell getprop ro.build.version.sdk
    "$runner" --host adb -s "$daylight_serial" install -r apps/android/app/build/outputs/apk/debug/app-debug.apk
    "$runner" --host adb -s "$daylight_serial" shell am start -W -n io.f7z.spiti/.MainActivity
fi

echo "Component results are in $artifacts_dir."
echo "Cross-client scenarios are listed in specs/049-android-iphone-parity/quickstart.md."
