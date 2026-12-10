#!/bin/sh
set -eu

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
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
trap 'rm -rf "$run_dir/results/derived"' EXIT

cd "$checkout"
git fetch --no-tags origin master
git switch --detach FETCH_HEAD
git rev-parse HEAD >"$run_dir/revision.txt"
rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-ios-macabi
apps/ios/scripts/build-notes-peer.sh
python3 apps/ios/scripts/check-idle-render.py "$run_dir/results" \
    --runtime "$runtime" --device-type "$device_type"
