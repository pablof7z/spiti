#!/usr/bin/env bash
# Run inside the M1 Android emulator runner after both app test targets are built.
set -euo pipefail

artifacts=$1
simulator=$2
shift 2
root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"
[[ "${ANDROID_SERIAL:-}" == emulator-* ]]
adapter=(adb -s "$ANDROID_SERIAL")
exchange="$(mktemp -d "$artifacts/.app-exchange.XXXXXX")"
ios_pid=
android_pid=
cleanup() {
    for pid in "$ios_pid" "$android_pid"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
        fi
    done
    "${adapter[@]}" shell -n run-as io.f7z.spiti rm -f files/spiti-iphone-received 2>/dev/null || true
    rm -rf "$exchange"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

"${adapter[@]}" install -r apps/android/app/build/outputs/apk/debug/app-debug.apk
"${adapter[@]}" install -r apps/android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
"${adapter[@]}" shell -n run-as io.f7z.spiti rm -f files/spiti-iphone-received

TEST_RUNNER_SPITI_LIVE_APP_EXCHANGE_DIR="$exchange" xcodebuild "$@" \
    -resultBundlePath "$artifacts/ios-app-exchange.xcresult" \
    -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testLiveAndroidInviteAndNoteExchange \
    -collect-test-diagnostics never test-without-building \
    < /dev/null > "$artifacts/ios-app-exchange.log" 2>&1 &
ios_pid=$!
deadline=$((SECONDS + 180))
until [[ -f "$exchange/iphone-invite-copied" ]]; do
    if ! kill -0 "$ios_pid" 2>/dev/null || (( SECONDS >= deadline )); then
        echo "iPhone did not copy a synthetic invite. See $artifacts/ios-app-exchange.log." >&2
        exit 1
    fi
    sleep 1
done

invite=$(xcrun simctl pbpaste "$simulator")
if [[ "$invite" != 'https://notes.f7z.io/invite#'* || ! "$invite" =~ ^[[:alnum:].:/_\#-]+$ ]]; then
    echo "Expected a Spiti+ invite on the simulator clipboard." >&2
    exit 1
fi
"${adapter[@]}" shell -n "am instrument -w -e class io.f7z.spiti.LiveAppExchangeUiTest -e spitiLiveAppInvite $invite io.f7z.spiti.test/androidx.test.runner.AndroidJUnitRunner" \
    < /dev/null > "$artifacts/android-app-exchange.log" 2>&1 &
android_pid=$!
unset invite

deadline=$((SECONDS + 180))
until [[ -f "$exchange/iphone-received" ]]; do
    if ! kill -0 "$ios_pid" 2>/dev/null || ! kill -0 "$android_pid" 2>/dev/null || (( SECONDS >= deadline )); then
        echo "The apps did not exchange both notes. See the app exchange logs in $artifacts." >&2
        exit 1
    fi
    sleep 1
done

"${adapter[@]}" shell -n run-as io.f7z.spiti touch files/spiti-iphone-received
wait "$android_pid"
android_pid=
grep -Fxq 'OK (1 test)' "$artifacts/android-app-exchange.log"
wait "$ios_pid"
ios_pid=
touch "$artifacts/app-exchange-passed"
echo "Both apps joined the synthetic group and displayed edits from the other device."
