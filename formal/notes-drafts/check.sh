#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TLA_JAR="${TLA2TOOLS_JAR:-$HOME/.cache/mosaico-formal/tla2tools.jar}"
EXPECTED_SHA256="23fd7a13617b05a86f2ed3de0d86776968fa1f4096bbff2f5db98190728d091d"

if [[ ! -f "$TLA_JAR" ]]; then
  echo "tla2tools.jar not found at $TLA_JAR. Set TLA2TOOLS_JAR or run /statechart once to install TLC." >&2
  exit 2
fi

ACTUAL_SHA256="$(shasum -a 256 "$TLA_JAR" | awk '{print $1}')"
if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" && "${TLA2TOOLS_ALLOW_ANY_VERSION:-0}" != "1" ]]; then
  echo "Unexpected tla2tools.jar SHA-256: $ACTUAL_SHA256 (expected $EXPECTED_SHA256). Set TLA2TOOLS_ALLOW_ANY_VERSION=1 to override." >&2
  exit 2
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/spiti-tlc-notes-drafts.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

java -XX:+UseParallelGC -cp "$TLA_JAR" tlc2.TLC \
  -workers auto \
  -metadir "$WORK_DIR/states" \
  -config "$SCRIPT_DIR/NotesDrafts.cfg" \
  "$SCRIPT_DIR/NotesDrafts.tla"
