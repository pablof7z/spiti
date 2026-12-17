#!/bin/sh
set -eu

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
output="$root/build/spiti-search"
sources="$output/Sources"
native="$output/Native"
if [ "$(uname -s)" = Darwin ]; then
    export MACOSX_DEPLOYMENT_TARGET=14.5
fi
bazel_bin=$(tools/bazelw info bazel-bin -c opt)
archive="${SPITI_SEARCH_NATIVE_ARCHIVE:-$bazel_bin/crates/notes-peer/libnotes_peer.a}"

if [ -z "${SPITI_SEARCH_NATIVE_ARCHIVE:-}" ]; then
    tools/bazelw build -c opt //crates/notes-peer:staticlib
fi

mkdir -p "$native" "$sources/NotesPeer" "$sources/notes_peerFFI" "$sources/spiti-search-engine"
tools/bazelw run //crates/notes-peer:notes-peer-bindgen -- \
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

rm -f "$sources/spiti-search-engine/MarkdownProseParser.swift" "$sources/spiti-search-engine/WorkspaceFilterModel.swift" "$sources/spiti-search-engine/SavedViewEvaluator.swift" "$sources/spiti-search-engine/SavedViewModels.swift"
for file in CalendarModel HouseholdRoster LayeredSettings MarkdownBlocks MarkdownEditingProjection NoteDocument NoteMarkdown \
    NoteSummary ViewEvaluator ViewModels SegmentedDocumentCodec TodosModel \
    WorkspaceIndex WorkspaceMentions WorkspacePath WorkspaceScope WorkspaceSearchIndex; do
    ln -sf "$root/apps/ios/Spiti/$file.swift" "$sources/spiti-search-engine/$file.swift"
done

swift build --package-path "$output" -c release --jobs 4
bin=$(swift build --package-path "$output" -c release --show-bin-path)
printf '\nSearch evaluator: %s/spiti-search-engine\n' "$bin"
