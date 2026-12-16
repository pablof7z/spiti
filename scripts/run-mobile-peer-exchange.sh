#!/usr/bin/env bash
# Run inside the M1 Android emulator runner after both test targets are built.
set -euo pipefail
artifacts="$1"
shift
root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"
exchange="$(mktemp -d "$artifacts/.exchange.XXXXXX")"
android_offer="mobile-exchange-${exchange##*.}"
android_results="$root/apps/android/core-peer/build/outputs/androidTest-results/connected/debug"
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
        adb shell -n run-as "$android_target" rm -f "files/$android_offer" "files/$android_offer.pending" >/dev/null 2>&1 || true
    fi
    if [[ -f "$exchange/android-started" && -d "$android_results" ]]; then
        find "$android_results" -type f -name 'TEST-*.xml' -newer "$exchange/android-started" \
            -exec cp '{}' "$artifacts/" \; || true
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
touch "$exchange/android-started"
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
    if ! kill -0 "$android_pid" 2>/dev/null || (( SECONDS >= deadline )); then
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
