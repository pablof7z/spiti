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
            -only-testing:SpitiTests/CrossPlatformFixturesTests test-without-building \
            2>&1 | tee "$artifacts_dir/ios-fixtures.log"
    fi
    (
        cd apps/android
        "$runner" --host ./gradlew --no-daemon :core-peer:assembleDebugAndroidTest --console=plain
    ) 2>&1 | tee "$artifacts_dir/android-exchange-build.log"

    rm -f "$artifacts_dir/exchange-passed"
    "$runner" --emulator bash -s -- "$artifacts_dir" "${ios_build_args[@]}" <<'MOBILE_EXCHANGE'
set -euo pipefail
artifacts="$1"
shift
exchange="$(mktemp -d "$artifacts/.exchange.XXXXXX")"
android_offer="mobile-exchange-${exchange##*.}"
ios_pid=
android_pid=
android_target=
cleanup() {
    if [[ -n "$android_pid" ]]; then
        kill "$android_pid" 2>/dev/null || true
        wait "$android_pid" 2>/dev/null || true
    fi
    if [[ -n "$ios_pid" ]]; then
        kill "$ios_pid" 2>/dev/null || true
        wait "$ios_pid" 2>/dev/null || true
    fi
    if [[ -n "$android_target" ]]; then
        adb shell -n run-as "$android_target" rm -f "files/$android_offer" "files/$android_offer.pending" || true
    fi
    rm -rf "$exchange"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

TEST_RUNNER_SPITI_MOBILE_EXCHANGE_DIR="$exchange" xcodebuild "$@" \
    -resultBundlePath "$artifacts/ios-exchange.xcresult" \
    -only-testing:SpitiTests/MobilePeerExchangeTests \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 360 \
    -maximum-test-execution-time-allowance 360 test-without-building \
    < /dev/null > "$artifacts/ios-exchange.log" 2>&1 &
ios_pid=$!
deadline=$((SECONDS + 180))
until [[ -s "$exchange/invite" ]]; do
    if ! kill -0 "$ios_pid" 2>/dev/null || (( SECONDS >= deadline )); then
        echo "iPhone produced no synthetic invite. See $artifacts/ios-exchange.log." >&2
        exit 1
    fi
    sleep 1
done

{
    IFS= read -r group
    IFS= read -r invite
    IFS= read -r pairing_token
    IFS= read -r inactive_group
} < "$exchange/invite"
rm "$exchange/invite"

cd apps/android
./gradlew --no-daemon :core-peer:connectedDebugAndroidTest --console=plain \
    -Pandroid.testInstrumentationRunnerArguments.class=io.f7z.spiti.peer.MobilePeerExchangeTest \
    -Pandroid.testInstrumentationRunnerArguments.mobileExchange=true \
    "-Pandroid.testInstrumentationRunnerArguments.mobileExchangeGroup=$group" \
    "-Pandroid.testInstrumentationRunnerArguments.mobileExchangeInvite=$invite" \
    "-Pandroid.testInstrumentationRunnerArguments.mobileExchangePairingToken=$pairing_token" \
    "-Pandroid.testInstrumentationRunnerArguments.mobileExchangeInactiveGroup=$inactive_group" \
    "-Pandroid.testInstrumentationRunnerArguments.mobileExchangeOfferFilename=$android_offer" \
    < /dev/null > "$artifacts/android-exchange.log" 2>&1 &
android_pid=$!

deadline=$((SECONDS + 240))
until [[ -e "$exchange/android-pairing" ]]; do
    if ! kill -0 "$android_pid" 2>/dev/null || ! kill -0 "$ios_pid" 2>/dev/null || (( SECONDS >= deadline )); then
        echo "Android produced no synthetic pairing offer. See $artifacts/android-exchange.log and ios-exchange.log." >&2
        exit 1
    fi
    if [[ -z "$android_target" ]]; then
        android_target="$(adb shell -n pm list instrumentation | tr -d '\r' | \
            sed -n 's|^instrumentation:io\.f7z\.spiti\.peer\.test/[^ ]* (target=\([^)]*\))$|\1|p')"
    fi
    if [[ -n "$android_target" ]] &&
        adb exec-out run-as "$android_target" cat "files/$android_offer" </dev/null > "$exchange/android-pairing.partial" 2>/dev/null &&
        [[ $(wc -l < "$exchange/android-pairing.partial") -eq 2 ]]; then
        mv "$exchange/android-pairing.partial" "$exchange/android-pairing"
        break
    fi
    sleep 1
done

if ! wait "$android_pid"; then
    echo "Android exchange failed. See $artifacts/android-exchange.log." >&2
    exit 1
fi
android_pid=
touch "$exchange/android-passed"

wait "$ios_pid"
ios_pid=
touch "$artifacts/exchange-passed"
echo "iPhone and Android verified shared data, paired devices, and revoked their sync access in both directions."
MOBILE_EXCHANGE
    if [[ ! -f "$artifacts_dir/exchange-passed" ]]; then
        echo "The mobile exchange did not complete. See $artifacts_dir." >&2
        exit 1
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
