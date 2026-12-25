#!/bin/sh
set -eu

# Run targeted Mac Catalyst XCTest suites inside an already-admitted sira slot.
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
cd "$root"

derived="${SPITI_MAC_TEST_DERIVED_DATA:-$HOME/Library/Caches/spiti-xcode-verify/maccatalyst-tests}"
spm="${SPITI_MAC_TEST_SPM_CACHE:-$HOME/Library/Caches/spiti-xcode-verify/spm}"
mkdir -p "$derived" "$spm"

args=""
for suite in "$@"; do
    args="$args -only-testing:$suite"
done

# shellcheck disable=SC2086
exec xcodebuild test \
    -project apps/ios/Spiti.xcodeproj \
    -scheme Spiti \
    -destination "platform=macOS,variant=Mac Catalyst" \
    -derivedDataPath "$derived" \
    -clonedSourcePackagesDirPath "$spm" \
    COMPILER_INDEX_STORE_ENABLE=NO \
    CODE_SIGNING_ALLOWED=NO \
    $args
