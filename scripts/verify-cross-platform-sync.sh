#!/usr/bin/env bash
# Run component suites and, with an iPhone destination, a native peer exchange.
set -euo pipefail

root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
artifacts_dir="${SPITI_E2E_ARTIFACTS_DIR:-$(mktemp -d /tmp/spiti-mobile-checks.XXXXXX)}"
ios_device=""
daylight_serial=""
exchange_only=false

if [[ "$(hostname)" != M1-laptop.local ]]; then
    echo "Run the Android suites on M1-laptop.local." >&2
    exit 2
fi

while (( $# )); do
    case "$1" in
        --ios-device) ios_device="${2:?Pass a disposable iPhone simulator UUID}"; shift 2 ;;
        --daylight) daylight_serial="${2:?Pass the Daylight USB serial}"; shift 2 ;;
        --exchange-only) exchange_only=true; shift ;;
        --skip-ios) shift ;;
        *) echo "Usage: $0 [--ios-device UUID] [--daylight SERIAL] [--exchange-only]" >&2; exit 2 ;;
    esac
done

if [[ "$exchange_only" == true ]]; then
    if [[ -z "$ios_device" ]]; then
        echo "--exchange-only requires --ios-device with a disposable iPhone simulator UUID." >&2
        exit 2
    fi
    if [[ -n "$daylight_serial" ]]; then
        echo "Run without --exchange-only to build an APK for Daylight." >&2
        exit 2
    fi
fi

mkdir -p "$artifacts_dir"
artifacts_dir="$(cd "$artifacts_dir" && pwd)"
cd "$root"
git rev-parse HEAD | tee "$artifacts_dir/revision.txt"
python3 apps/android/scripts/check-android-guardrails.py
python3 apps/ios/scripts/check-ios-guardrails.py

export PATH="$HOME/.cargo/bin:$PATH"
"$runner" --host apps/android/scripts/build-notes-peer.sh

if [[ "$exchange_only" == false ]]; then
    (
        cd apps/android
        "$runner" --host ./gradlew --no-daemon assembleDebug testDebugUnitTest --console=plain
        "$runner" --emulator ./gradlew --no-daemon connectedDebugAndroidTest --console=plain
    ) 2>&1 | tee "$artifacts_dir/android.log"

fi

if [[ -n "$ios_device" ]]; then
    apps/ios/scripts/build-notes-peer.sh
    ios_build_args=(-project apps/ios/Spiti.xcodeproj -scheme Spiti
        -destination "id=$ios_device" -derivedDataPath "${SPITI_E2E_IOS_BUILD_DIR:-$artifacts_dir/ios-build}"
        -parallel-testing-enabled NO)
    xcodebuild "${ios_build_args[@]}" build-for-testing 2>&1 | tee "$artifacts_dir/ios-build.log"
    if [[ "$exchange_only" == false ]]; then
        xcodebuild "${ios_build_args[@]}" \
            -resultBundlePath "$artifacts_dir/ios-fixtures.xcresult" \
            -only-testing:SpitiTests/CrossPlatformFixturesTests -only-testing:SpitiTests/KanbanTests \
            test-without-building \
            2>&1 | tee "$artifacts_dir/ios-fixtures.log"
    fi
    (
        cd apps/android
        "$runner" --host ./gradlew --no-daemon :core-peer:assembleDebugAndroidTest --console=plain
    ) 2>&1 | tee "$artifacts_dir/android-exchange-build.log"

    rm -f "$artifacts_dir/exchange-passed"
    "$runner" --emulator "$root/scripts/run-mobile-peer-exchange.sh" "$artifacts_dir" "${ios_build_args[@]}"
    if [[ ! -f "$artifacts_dir/exchange-passed" ]]; then
        echo "The mobile exchange did not complete. See $artifacts_dir." >&2
        exit 1
    fi
    if [[ "$exchange_only" == false ]]; then
        ios_app_args=(-project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview
            -destination "id=$ios_device" -derivedDataPath "${SPITI_E2E_IOS_BUILD_DIR:-$artifacts_dir/ios-build}"
            -parallel-testing-enabled NO)
        xcodebuild "${ios_app_args[@]}" build-for-testing 2>&1 | tee "$artifacts_dir/ios-app-exchange-build.log"
        rm -f "$artifacts_dir/app-exchange-passed"
        "$runner" --emulator bash "$root/scripts/run-mobile-app-exchange.sh" \
            "$artifacts_dir" "$ios_device" "${ios_app_args[@]}"
    fi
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

echo "Results are in $artifacts_dir."
