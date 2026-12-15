#!/bin/sh
set -eu

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
output="$root/build/spiti-search"
sources="$output/Sources"
native="$output/Native"
target_dir="${CARGO_TARGET_DIR:-$root/target}"
case "$target_dir" in /*) ;; *) target_dir="$root/$target_dir" ;; esac
archive="${SPITI_SEARCH_NATIVE_ARCHIVE:-$target_dir/release/libnotes_peer.a}"
if [ "$(uname -s)" = Darwin ]; then
    export MACOSX_DEPLOYMENT_TARGET=14.5
fi

if [ -z "${SPITI_SEARCH_NATIVE_ARCHIVE:-}" ]; then
    CARGO_TARGET_DIR="$target_dir" cargo build --locked -p notes-peer --release --lib
fi

mkdir -p "$native" "$sources/NotesPeer" "$sources/notes_peerFFI" "$sources/spiti-search-engine"
CARGO_TARGET_DIR="$target_dir" cargo run --locked -p notes-peer --features bindgen --bin notes-peer-bindgen -- \
    generate "$archive" --library --language swift --out-dir "$native"
ln -sf "$archive" "$native/libnotes_peer.a"

cp apps/backend/search-engine/Package.swift "$output/Package.swift"
mkdir -p "$output/Tests/SavedQueryTests"
ln -sf "$root/apps/backend/search-engine/Tests/SavedQueryTests.swift" "$output/Tests/SavedQueryTests/SavedQueryTests.swift"
ln -sf "$root/apps/backend/search-engine/main.swift" "$sources/spiti-search-engine/main.swift"
ln -sf "$native/notes_peer.swift" "$sources/NotesPeer/notes_peer.swift"
ln -sf "$native/notes_peerFFI.h" "$sources/notes_peerFFI/notes_peerFFI.h"
cat > "$sources/notes_peerFFI/module.modulemap" <<'MAP'
module notes_peerFFI {
    header "notes_peerFFI.h"
    export *
}
MAP

for file in CalendarModel HouseholdRoster MarkdownBlocks MarkdownEditingProjection NoteDocument NoteMarkdown \
    NoteSummary SavedViewEvaluator SavedViewModels SegmentedDocumentCodec TodosModel WorkspaceFilterModel \
    WorkspaceIndex WorkspaceMentions WorkspacePath WorkspaceScope; do
    ln -sf "$root/apps/ios/Spiti/$file.swift" "$sources/spiti-search-engine/$file.swift"
done

swift build --package-path "$output" -c release --jobs 4
bin=$(swift build --package-path "$output" -c release --show-bin-path)
printf '\nSearch evaluator: %s/spiti-search-engine\n' "$bin"
