#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <export-spiti-app-path>" >&2
  exit 2
fi

DEST="$1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

exec tools/xcode-verify \
  --export-product "Release-maccatalyst/Spiti.app=${DEST}" \
  build \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Release \
  -destination "platform=macOS,arch=arm64,variant=Mac Catalyst" \
  -allowProvisioningUpdates
