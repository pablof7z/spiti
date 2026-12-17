# Universal Attachments

Universal Attachments lets household members attach any non-Markdown file (photos, voice notes/audio, PDFs, archives, documents) to any note. Attachments are stored as ordinary files in the note's companion directory (`path1/image.jpg`, root `/` → `image.jpg`), synced disk-to-disk over QUIC `BLOB_ALPN` with BLAKE3 verification and no file-size cap, and rendered inline only for images and audio (with a generic OS-viewer chip for all other files).

## Sub-features

- `companion-placement`: Attaching `file.ext` to `/path1` stores it at `path1/file.ext` (root `/` → `file.ext`), deduplicating identical `(path, blake3_hash)` entries and disambiguating byte-different collisions (`-2`, `-3`, …).
- `angle-bracket-links`: Emits standard Markdown `![label](relative/path)` and wraps destinations containing spaces or parentheses in `<...>`, round-tripping through `SegmentedDocumentCodec`.
- `inline-renderers`: Renders images inline (tap for lightbox), audio/voice notes inline (`InlineAudioAttachmentView` with native play/pause + `Slider` scrubber), downloading blobs with `ProgressView`, and all other files as `FileAttachmentChipView` (`UIButton.Configuration`) opening `QuickLookPreview` (`QLPreviewController`).
- `attach-entry-points`: Native Attach `Menu` (`Photo Library`, `Take Photo`, `Record Voice Note`, `Choose File`), universal drag-and-drop, and pasteboard (`Cmd+V`) with `.md`/directory short-circuit rejection and uncommitted draft materialization before placement.
- `lifecycle-sync`: Note/folder moves relocate companion assets and rewrite links atomically; note deletes remove unreferenced companion assets while preserving cross-note referenced files.

## How to get to it (user POV)

- Open any note and tap/click the paperclip **Attach** menu in the editor toolbar (or iOS keyboard accessory bar) to choose **Photo Library**, **Take Photo** (iOS), **Record Voice Note**, or **Choose File**.
- Drag and drop any file(s) from Finder/Files onto the editor, or paste an image/file with `Cmd+V`.
- Tap any attached file chip (e.g. PDF) or plain `[label](path)` attachment link to open it in Quick Look (iOS/Mac) or the OS viewer (Android).

## Driving it with verify-spiti.sh

Preconditions:
- `build/notes-peer/NotesPeer/Package.swift` is built (`apps/ios/scripts/build-notes-peer.sh`).
- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` exits `0`.

- **Verify native UI hierarchy & companion-dir placement (Mac Catalyst):** Run `tools/xcode-verify -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:SpitiTests/AttachmentUIHierarchyTests test`. Expect all 6 tests to pass (`QLPreviewController`, `UISlider`, `UIButton`, `UIActivityIndicatorView`, `UINavigationController`/`UINavigationBar`, plus companion-dir dedup/collision/angle-bracket/`.md`-rejection).
- **Verify streaming QUIC blob transfer (>10 MiB) & Rust workspace ops:** Run `tools/bazelw test //crates/notes-peer:folder_sync //crates/notes-peer:unit_test //apps/backend:tree_edit`. Expect all tests to pass.
- **Verify iOS & Android guardrails:** Run `python3 apps/ios/scripts/check-ios-guardrails.py && python3 apps/android/scripts/check-android-guardrails.py`. Expect both to exit `0`.

## Gotchas

- Never run `xcodebuild` with raw `-derivedDataPath` in the shared checkout; always use `tools/xcode-verify`.
- `LocalNotes::list_assets()` is strictly metadata-only; materialized OS-viewer file paths are produced lazily via `local_asset_path()`.
- On Mac Catalyst, Finder `Cmd+C` on `.md` files or directories populates `UIPasteboard.image` with a Finder icon — `WorkspaceMedia.extractPasteboardAttachments` must short-circuit on local `pasteboard.urls` before inspecting `pasteboard.image`.
