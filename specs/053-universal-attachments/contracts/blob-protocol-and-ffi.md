# Contracts: Blob Transfer Protocol & UniFFI Attachment API

## 1. QUIC Blob Transfer Protocol (`BLOB_ALPN = b"household/notes/blobs/1"`)

Runs on the existing `iroh::Endpoint` alongside `ALPN = b"household/notes/loro/1"`.

### Authorization
- Incoming connections on `BLOB_ALPN` MUST verify `conn.remote_id()` is a known authorized device in the group's membership state before accepting any stream. Unauthorized peers are closed immediately.

### Wire Framing (per bidirectional QUIC stream)
1. **Request** (client -> server, then `send.finish()`):
   - 1 byte version (`0x01`)
   - 32 bytes raw BLAKE3 hash (`[u8; 32]`)
2. **Response** (server -> client):
   - 1 byte status:
     - `0x00` = `OK`, followed by 8-byte big-endian `u64` byte length, followed by exact raw file bytes streamed in 64 KiB chunks until EOF.
     - `0x01` = `NotFound` (server does not currently hold this blob on disk).
     - `0x02` = `Unauthorized`.
3. **Verification**:
   - Client streams response bytes directly into `<state_dir>/blobs/.tmp-<uuid>` while computing BLAKE3 incrementally.
   - Client verifies `bytes_written == declared_len` AND `computed_blake3 == requested_blake3`.
   - On match: atomic rename to `<state_dir>/blobs/<blake3_hex>`.
   - On mismatch or stream error: delete temp file and return error.

## 2. UniFFI API (`crates/notes-peer/src/ffi.rs`)

```rust
#[derive(uniffi::Enum, Clone, Copy, Debug, Eq, PartialEq)]
pub enum PeerAttachmentKind {
    Image,
    Audio,
    File,
}

#[derive(uniffi::Record)]
pub struct PeerAssetMeta {
    pub path: String,
    pub blake3_hash: String,
    pub byte_len: u64,
    pub kind: PeerAttachmentKind,
    pub local_path: Option<String>,
}

#[derive(uniffi::Enum, Clone, Debug, Eq, PartialEq)]
pub enum ResolvedWorkspaceLink {
    External { url: String },
    Attachment { asset_path: String, kind: PeerAttachmentKind },
    Note { storage_path: String },
}
```

### Deleted Legacy Byte-Carrying FFI APIs
- `PeerAsset` (byte-carrying record), `LocalNotes::assets()`, `LocalNotes::read_asset()`, and `LocalNotes::save_asset()` are deleted in the same wave.

### Exported Free Functions
- `propose_asset_path(companion_dir: String, original_filename: String, existing: Vec<PeerAssetMeta>, new_blake3_hash: String) -> Option<String>`
- `classify_attachment_kind(path: String) -> PeerAttachmentKind`
- `format_markdown_destination(relative_path: String) -> String`
- `hash_file_blake3(file_path: String) -> Result<String, WorkspaceError>`

### Exported `LocalNotes` Methods
- `list_assets(&self) -> Result<Vec<PeerAssetMeta>, WorkspaceError>` — returns catalog metadata + resolved `local_path` if present on disk (never reads file bytes).
- `import_asset_from_file(&self, src_file_path: String, target_asset_path: String) -> Result<PeerAssetMeta, WorkspaceError>` — single streaming file-path ingestion boundary; hashes & stores into blob store, records in `ASSETS_ROOM`, projects to folder mirror if configured.
- `local_asset_path(&self, asset_path: String) -> Result<Option<String>, WorkspaceError>` — returns a local file path carrying the original filename/extension if the blob is present on disk; `None` if not yet downloaded.
- `resolve_workspace_link(&self, raw_target: String, from_storage_path: String) -> Option<ResolvedWorkspaceLink>` — asset-first unified link resolution.
- `move_note_tree(&self, source_paths: Vec<String>, dest_dir: String, is_directory: bool, source_dir: Option<String>) -> Result<PeerWorkspaceMoveResult, WorkspaceError>` — transactional note + companion-dir asset move with collision checks and cross-workspace link rewrite.
- `delete_notes_with_assets(&self, paths: Vec<String>) -> Result<(), WorkspaceError>` — transactional note deletion + tombstoning of unreferenced companion-dir assets.
