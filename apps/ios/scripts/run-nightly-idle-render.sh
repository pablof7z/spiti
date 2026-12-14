#!/bin/sh
set -eu

umask 077
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

runtime="${1:?pass the installed iOS simulator runtime identifier}"
device_type="${2:?pass a simulator device type compatible with the runtime}"
support="$HOME/Library/Application Support/SpitiIdleRender"
checkout="$support/checkout"
runs="$HOME/Library/Logs/SpitiIdleRender/runs"
export RUSTUP_HOME="$support/rustup"

# Wait for the next scheduled run if someone is using the laptop.
idle_ns=$(ioreg -r -c IOHIDSystem -d 1 | awk '/"HIDIdleTime"/ {print $NF; exit}')
if [ "${idle_ns:-0}" -lt 300000000000 ]; then
    date '+%Y-%m-%d %H:%M:%S: skipped idle rendering check (recent keyboard or pointer activity)'
    exit 0
fi

mkdir -p "$runs"
find "$runs" -mindepth 1 -maxdepth 1 -type d -name '20??-??-??T*' -mtime +7 -exec rm -rf {} +
run_dir=$(mktemp -d "$runs/$(date -u +%Y-%m-%dT%H%M%SZ).XXXXXX")
echo "Spiti+ idle rendering results: $run_dir"
exec >"$run_dir/run.log" 2>&1
# The review builds notes-peer inside its own clone; its Cargo target is a 9-10 GiB
# cache that no later run reuses, so drop it with the derived data (each run is
# otherwise kept for seven days).
trap 'rm -rf "$run_dir/results/derived" "$run_dir/review-checkout/target"' EXIT

cd "$checkout"
revision=$(git rev-parse HEAD)
printf '%s\n' "$revision" >"$run_dir/revision.txt"
test_status=0
rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-ios-macabi &&
    apps/ios/scripts/build-notes-peer.sh &&
    python3 apps/ios/scripts/check-idle-render.py "$run_dir/results" \
        --runtime "$runtime" --device-type "$device_type" ||
    test_status=$?
printf '%s\n' "$test_status" >"$run_dir/test-exit-code.txt"
rm -rf "$run_dir/results/derived"

review_checkout="$run_dir/review-checkout"
git clone --quiet --local --no-checkout "$checkout" "$review_checkout"
git -C "$review_checkout" remote set-url origin "$(git remote get-url origin)"
git -C "$review_checkout" switch --quiet --detach "$revision"
review_status=0
{
    cat apps/ios/scripts/review-idle-render.md
    printf '\nRun directory: %s\nTested revision: %s\nTest exit code: %s\nSimulator runtime: %s\nSimulator device type: %s\n' \
        "$run_dir" "$revision" "$test_status" "$runtime" "$device_type"
} | codex exec --ignore-user-config --sandbox danger-full-access -c 'approval_policy="never"' \
    --cd "$review_checkout" --json --output-last-message "$run_dir/review.md" - \
    >"$run_dir/review.jsonl" 2>"$run_dir/review.stderr.log" || review_status=$?
printf '%s\n' "$review_status" >"$run_dir/review-exit-code.txt"

if [ "$test_status" -ne 0 ]; then
    exit "$test_status"
fi
exit "$review_status"
