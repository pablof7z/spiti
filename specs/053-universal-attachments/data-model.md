# Data Model: Universal Attachments

## Entities

### `AssetCatalogEntry` (Rust: `crates/notes-peer/src/workspace.rs`)
- `id`: `Uuid` — unique immutable entry identifier in `ASSETS_ROOM`.
- `path`: `AssetPath` — NFC-normalized, portable relative workspace path; MUST NOT end with `.md`, start with `.`, or contain `<>:"|?*\` or reserved Windows device stems; max 1024 bytes total / 240 bytes per component.
- `blake3_hash`: `[u8; 32]` (stored as 64-char lowercase hex string in Loro `hashes` map) — authoritative BLAKE3 digest of the file bytes.
- `byte_len`: `u64` (stored as non-negative `i64` in Loro `sizes` map) — exact byte length of the file.
- `tombstoned`: `bool` (presence in Loro `tombstones` map) — monotonic deletion marker; once tombstoned, never removed.

### `PeerAssetMeta` (UniFFI record: `crates/notes-peer/src/ffi.rs`)
- `path`: `String` — canonical relative workspace asset path (e.g. `path1/image.jpg`).
- `blake3_hash`: `String` — 64-char lowercase hex BLAKE3 digest.
- `byte_len`: `u64` — exact byte length on disk.
- `local_path`: `Option<String>` — absolute local filesystem path when the verified blob is present on disk; `None` while awaiting peer transfer.

### `LocalBlobStore` (Rust: `crates/notes-peer/src/blobs.rs`)
- **Content-addressed backing store**: `<state_dir>/blobs/<blake3_hex>` (plain file, written atomically via `<state_dir>/blobs/.tmp-<uuid>` after full streaming BLAKE3 verification).
- **Workspace mirror projection (desktop/daemon)**: Plain file at `<workspace_folder>/<asset.path>`, copied/hard-linked from blob store or ingested directly into blob store on folder reconciliation.
- **Mobile viewer materialization**: On iOS/Mac Catalyst/Android, `ensure_asset_local(asset_path)` returns a local file path carrying the original filename/extension (e.g. `<state_dir>/attachments/<asset.path>` hard-linked or copied from `<state_dir>/blobs/<blake3_hex>`) so `QLPreviewController`, `AVAudioPlayer`, and Android `FileProvider` infer the exact filename and MIME/UTType.

### `AttachmentKind` (Swift & Kotlin)
- `image`: `.jpg`, `.jpeg`, `.png`, `.webp`, `.heic`, `.heif`, `.gif`
- `audio`: `.m4a`, `.mp3`, `.wav`, `.aac`, `.ogg`, `.opus`, `.caf`, `.flac`
- `file`: all other non-`.md` file extensions (including `.pdf`, `.zip`, `.docx`, `.mp4`, etc.)

### `SegmentedBlock.attachment` (Swift & Kotlin)
- `id`: `UUID` / `String`
- `label`: `String` — Markdown alt/label text (`![label](...)`)
- `target`: `String` — raw relative path target (unwrapped from `<...>` in memory; serialized with `<...>` if containing whitespace or `(` / `)`)

## State Transitions

1. **Attach local file**: `SourceFile` -> stream-hash BLAKE3 -> `propose_asset_path(companion_dir, filename, existing, hash)` -> store in `LocalBlobStore` -> record `(id, path, blake3_hash, byte_len)` in `ASSETS_ROOM` -> materialize at `<workspace>/<path>` (if folder-backed) -> insert Markdown `![label](relative_or_angle_path)`.
2. **Remote peer receives catalog update**: `ASSETS_ROOM` syncs `(path, blake3_hash, byte_len)` -> `local_path` is `None` until fetched -> background/on-demand `BLOB_ALPN` stream fetches bytes to `.tmp` -> verifies `blake3 == blake3_hash` and `len == byte_len` -> atomic rename into `LocalBlobStore` -> notifies UI (`assetRevisionTick` / `assetRevision`).
3. **Move note**: `moveNode` collects moved notes + companion-dir assets (`oldCompanion/*` -> `newCompanion/*`), tombstones old asset catalog entries and inserts new entries pointing to the **same `blake3_hash` & `byte_len`** (zero re-copying over network!), moves mirror files on disk, and rewrites all `![...]` and `[...]` links across all notes.
4. **Delete note**: `softDelete` / `deleteNotes` tombstones the deleted notes and tombstones companion-dir assets not referenced by any remaining live note.
