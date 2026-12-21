#!/bin/sh
set -eu

# On M3, acquire the host build slot before taking the shared Cargo target lock.
# Hold both through cross-compilation, UniFFI generation, export, and cache retention.
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
exec python3 "$root/tools/build_notes_peer.py" "$@"
