# Research & Architectural Decisions: Universal Attachments

## 1. Blob Transfer Protocol Over Existing `iroh 1.6.0`
- **Decision**: Add a dedicated ALPN `b"household/notes/blobs/1"` (`BLOB_ALPN`) on the existing `iroh::Endpoint` (`alpns(vec![ALPN, BLOB_ALPN])`) using a minimal framed request/response stream (`GetBlob { blake3: [u8; 32] }` -> `Status(u8) + u64 len + raw byte stream`) over `tokio::io` with streaming `blake3::Hasher` verification.
- **Rationale**: Reuses the exact `iroh 1.6.0` endpoint, peer discovery, relay fallback, and group member authorization already in `crates/notes-peer`, requires zero new crate dependencies (no `Cargo.lock` / Bazel `crate_universe` churn), has no frame/message size cap, and streams directly disk-to-disk without holding files in RAM or blocking Loro sync streams.
- **Alternatives considered**:
  - `iroh-blobs` crate: adds heavy transitive dependency tree and Bazel `crate_universe` lockfile churn for a simple single-hash `GetBlob` streaming exchange.
  - Storing chunks in Loro rooms: violates core rule ("Never put binary files in Loro"), bloats CRDT history, and hits `MAX_MESSAGE_SIZE`.

## 2. `ASSETS_ROOM` Catalog Schema & One-Time Migration
- **Decision**: Store lightweight metadata in `ASSETS_ROOM`: `paths` map (`id -> AssetPath`), `hashes` map (`id -> hex blake3`), `sizes` map (`id -> i64 byte_len`), and `tombstones` set (`id -> true`). On startup, perform a one-time migration of any legacy `asset/{uuid}` Loro rooms: extract bytes to disk blob store, backfill `hashes`/`sizes` in `ASSETS_ROOM`, and delete legacy `asset/{uuid}` checkpoints from SQLite.
- **Rationale**: Keeps `ASSETS_ROOM` tiny and monotonic, preserves existing `AssetsCatalog` validation invariants (append-only IDs + monotonic tombstones), and eliminates all binary bytes from SQLite and Loro in one clean wave with zero runtime dual-path shims.

## 3. Companion-Directory Path Sanitization & Deduplication
- **Decision**: Implement `propose_asset_path(companion_dir, original_filename, existing_assets, new_blake3)` in `crates/notes-peer/src/workspace_path.rs` and export via UniFFI.
- **Rationale**: Single source of truth across Rust, iOS, Mac Catalyst, and Android. Normalizes Unicode to NFC (handling macOS APFS NFD filenames), replaces forbidden portable-path chars (`<>:"|?*\` and control chars) with `-`, trims leading `.` and trailing `.`/space, avoids Windows reserved device stems (`CON`, `PRN`, `AUX`, `NUL`, `COM1-9`, `LPT1-9`), truncates >240-byte names while preserving extension, reuses the existing path when `(path, blake3)` matches, and disambiguates byte-different collisions with `-2`, `-3`, etc.

## 4. File-Path FFI Contract & Eliminating RAM Byte Caches
- **Decision**: Replace `notes.assets() -> Vec<PeerAsset>` (which carried `bytes: Vec<u8>`) with `list_assets() -> Vec<PeerAssetMeta>` (`path`, `blake3_hash`, `byte_len`, `local_path: Option<String>`), `import_asset_from_file(src_path, dst_asset_path) -> PeerAssetMeta`, `ensure_asset_local(asset_path) -> Option<String>`, and atomic asset move/delete support in `apply_workspace_changes`.
- **Rationale**: Eliminates OOM risk for large files, aligns with `QLPreviewController` / `AVAudioPlayer` / Android `FileProvider` (all of which require a local file path on disk), and removes `cachedAssets: [String: Data]` (iOS) and `ConcurrentHashMap<String, ByteArray>` (Android).

## 5. Markdown Parsing, Angle-Bracket Destinations & Plain Links
- **Decision**: Upgrade standalone attachment regexes and `rewriteRelativeLinks` regexes on both iOS and Android from `[^)\r\n]+` to `(<[^>\r\n]+>|[^)\r\n]+)`. Emit `<relative/path>` whenever the relative path contains whitespace or `(` / `)`. Check live asset catalog membership before falling back to `LogicalPath` note resolution for plain `[label](path)` links.
- **Rationale**: Ensures original filenames like `Q3 Report (Final).pdf` and `photo (1).jpg` parse as attachment blocks and survive note moves without truncation or `.md` suffix corruption.

## 6. Draft Notes, Move/Delete Lifecycle, and Platform Edge Cases
- **Decision**:
  - Materialize uncommitted drafts to their real storage path before computing `companion_dir` across all attachment entry points (toolbar, drop, paste, voice recording) on both iOS and Android.
  - Move companion-dir assets atomically with moved notes and include asset paths in move collision checks; tombstone unreferenced companion-dir assets on note delete.
  - Guard Android `ContactDetailScreen` and all icon resolvers with `isSupportedImagePath` before calling `resolveAssetLink`.
  - Short-circuit Mac Catalyst pasteboard/drop when `fileURL` points to a `.md` file or directory so it never falls through to `pasteboard.image` (Finder icon).
  - Add `NSMicrophoneUsageDescription`, `com.apple.security.device.audio-input`, Android `RECORD_AUDIO`, and Android `FileProvider` `<files-path>` root.
