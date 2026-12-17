use std::{
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use iroh::endpoint::Connection;
use loro::LoroValue;
use tokio::time::timeout;
use uuid::Uuid;

use crate::{checkpoint::CheckpointStore, workspace::ASSETS_ROOM, workspace_path::AssetPath};

const BLOB_OP_GET: u8 = 0x01;
const BLOB_OP_PUT: u8 = 0x02;
const STATUS_OK: u8 = 0x00;
const STATUS_NOT_FOUND: u8 = 0x01;
const STATUS_REJECTED: u8 = 0x02;
const CHUNK_BYTES: usize = 64 * 1024;
const STREAM_IO_TIMEOUT: Duration = Duration::from_secs(30);

/// Disk-backed, content-addressed blob storage (BLAKE3) with optional
/// filename-preserving attachment views for OS viewers (`QLPreviewController`,
/// `AVAudioPlayer`, Android `FileProvider`).
#[derive(Clone, Debug)]
pub struct LocalBlobStore {
    blobs_dir: PathBuf,
    attachments_dir: PathBuf,
}

impl LocalBlobStore {
    pub fn for_state_path(state_path: &Path) -> Self {
        let root = state_path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        Self::new(root.join("blobs"), root.join("attachments"))
    }

    pub fn new(blobs_dir: PathBuf, attachments_dir: PathBuf) -> Self {
        Self {
            blobs_dir,
            attachments_dir,
        }
    }

    pub fn blobs_dir(&self) -> &Path {
        &self.blobs_dir
    }

    pub fn attachments_dir(&self) -> &Path {
        &self.attachments_dir
    }

    pub fn blob_path(&self, hash: &[u8; 32]) -> PathBuf {
        let hex = blake3::Hash::from_bytes(*hash).to_hex().to_string();
        self.blobs_dir.join(hex)
    }

    pub fn has_blob(&self, hash: &[u8; 32]) -> bool {
        self.blob_path(hash)
            .metadata()
            .is_ok_and(|meta| meta.is_file())
    }

    /// Streams `src_path` into the content-addressed blob store, returning
    /// `(blake3_hash, byte_len)`. No file-size cap; never loads the file into RAM.
    pub fn ingest_file(&self, src_path: &Path) -> Result<([u8; 32], u64)> {
        let mut src = File::open(src_path)
            .with_context(|| format!("could not open attachment source {}", src_path.display()))?;
        self.ingest_reader(&mut src)
    }

    /// Streams any `Read` source into the content-addressed blob store.
    pub fn ingest_reader(&self, reader: &mut impl Read) -> Result<([u8; 32], u64)> {
        fs::create_dir_all(&self.blobs_dir)?;
        let tmp = self.blobs_dir.join(format!(".tmp-{}", Uuid::new_v4()));
        let result = (|| -> Result<([u8; 32], u64)> {
            let mut dst = File::create(&tmp)?;
            let mut hasher = blake3::Hasher::new();
            let mut buf = [0u8; CHUNK_BYTES];
            let mut total = 0u64;
            loop {
                let n = reader.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                hasher.update(&buf[..n]);
                dst.write_all(&buf[..n])?;
                total += n as u64;
            }
            dst.flush()?;
            drop(dst);
            let hash = *hasher.finalize().as_bytes();
            let final_path = self.blob_path(&hash);
            if final_path.exists() {
                let _ = fs::remove_file(&tmp);
            } else {
                fs::rename(&tmp, &final_path)?;
            }
            Ok((hash, total))
        })();
        if result.is_err() {
            let _ = fs::remove_file(&tmp);
        }
        result
    }

    /// Materializes a verified blob at `<attachments_dir>/<asset_path>` (hard-link
    /// with streaming copy fallback) so OS viewers receive the exact filename and
    /// extension. Returns `Ok(None)` if the blob is not yet present locally.
    pub fn materialize_for_asset(
        &self,
        asset_path: &AssetPath,
        hash: &[u8; 32],
    ) -> Result<Option<PathBuf>> {
        let blob = self.blob_path(hash);
        let Ok(blob_meta) = blob.metadata() else {
            return Ok(None);
        };
        if !blob_meta.is_file() {
            return Ok(None);
        }
        let target = self.attachments_dir.join(asset_path.as_str());
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        if let Ok(target_meta) = target.metadata() {
            if target_meta.is_file() {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::MetadataExt;
                    if target_meta.ino() == blob_meta.ino() && target_meta.dev() == blob_meta.dev()
                    {
                        return Ok(Some(target));
                    }
                }
                if target_meta.len() == blob_meta.len() {
                    if let Ok((existing_hash, _)) = hash_file_blake3(&target) {
                        if existing_hash == *hash {
                            return Ok(Some(target));
                        }
                    }
                }
            }
            let _ = fs::remove_file(&target);
        }
        if fs::hard_link(&blob, &target).is_err() {
            let tmp = self
                .attachments_dir
                .join(format!(".tmp-{}", Uuid::new_v4()));
            let copy_res = (|| -> Result<()> {
                let mut src = File::open(&blob)?;
                let mut dst = File::create(&tmp)?;
                std::io::copy(&mut src, &mut dst)?;
                dst.flush()?;
                drop(dst);
                fs::rename(&tmp, &target)?;
                Ok(())
            })();
            if copy_res.is_err() {
                let _ = fs::remove_file(&tmp);
            }
            copy_res?;
        }
        Ok(Some(target))
    }

    /// Removes a materialized view file if present (does not delete the content-addressed blob).
    pub fn remove_materialized(&self, asset_path: &AssetPath) {
        let target = self.attachments_dir.join(asset_path.as_str());
        let _ = fs::remove_file(target);
    }
}

pub fn hash_file_blake3(path: &Path) -> Result<([u8; 32], u64)> {
    let mut file = File::open(path)?;
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0u8; CHUNK_BYTES];
    let mut total = 0u64;
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok((*hasher.finalize().as_bytes(), total))
}

/// Serves incoming `BLOB_ALPN` streams on an already-authorized peer connection.
/// Streams blobs directly from disk in 64 KiB chunks with no size cap.
pub async fn serve_blob_connection(conn: Connection, store: LocalBlobStore) {
    loop {
        let Ok((mut send, mut recv)) = conn.accept_bi().await else {
            break;
        };
        let store = store.clone();
        tokio::spawn(async move {
            let mut req = [0u8; 33];
            if timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut req))
                .await
                .is_err()
            {
                return;
            }
            let op = req[0];
            let mut hash = [0u8; 32];
            hash.copy_from_slice(&req[1..33]);

            if op == BLOB_OP_PUT {
                let mut len_buf = [0u8; 8];
                if timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut len_buf))
                    .await
                    .is_err()
                {
                    return;
                }
                let expected_len = u64::from_be_bytes(len_buf);
                if store.has_blob(&hash) {
                    let _ = send.write_all(&[STATUS_OK]).await;
                    let _ = send.finish();
                    return;
                }
                if fs::create_dir_all(store.blobs_dir()).is_err() {
                    let _ = send.write_all(&[STATUS_REJECTED]).await;
                    let _ = send.finish();
                    return;
                }
                let tmp = store.blobs_dir().join(format!(".tmp-{}", Uuid::new_v4()));
                let ok = async {
                    let mut dst = File::create(&tmp)?;
                    let mut hasher = blake3::Hasher::new();
                    let mut buf = vec![0u8; CHUNK_BYTES];
                    let mut written = 0u64;
                    loop {
                        let Some(n) = timeout(STREAM_IO_TIMEOUT, recv.read(&mut buf)).await??
                        else {
                            break;
                        };
                        written += n as u64;
                        ensure!(written <= expected_len, "put blob overflow");
                        hasher.update(&buf[..n]);
                        dst.write_all(&buf[..n])?;
                    }
                    dst.flush()?;
                    drop(dst);
                    ensure!(written == expected_len, "put blob truncated");
                    ensure!(
                        *hasher.finalize().as_bytes() == hash,
                        "put blob hash mismatch"
                    );
                    let final_path = store.blob_path(&hash);
                    if final_path.exists() {
                        let _ = fs::remove_file(&tmp);
                    } else {
                        fs::rename(&tmp, &final_path)?;
                    }
                    Ok::<(), anyhow::Error>(())
                }
                .await
                .is_ok();
                if !ok {
                    let _ = fs::remove_file(&tmp);
                }
                let _ = send
                    .write_all(&[if ok { STATUS_OK } else { STATUS_REJECTED }])
                    .await;
                let _ = send.finish();
                return;
            }

            if op != BLOB_OP_GET {
                return;
            }
            let path = store.blob_path(&hash);
            let Ok(mut file) = File::open(&path) else {
                let _ = send.write_all(&[STATUS_NOT_FOUND]).await;
                let _ = send.finish();
                return;
            };
            let Ok(meta) = file.metadata() else {
                let _ = send.write_all(&[STATUS_NOT_FOUND]).await;
                let _ = send.finish();
                return;
            };
            let len = meta.len();
            let mut header = [0u8; 9];
            header[0] = STATUS_OK;
            header[1..9].copy_from_slice(&len.to_be_bytes());
            if timeout(STREAM_IO_TIMEOUT, send.write_all(&header))
                .await
                .is_err()
            {
                return;
            }
            let mut buf = vec![0u8; CHUNK_BYTES];
            loop {
                let Ok(n) = file.read(&mut buf) else {
                    return;
                };
                if n == 0 {
                    break;
                }
                if timeout(STREAM_IO_TIMEOUT, send.write_all(&buf[..n]))
                    .await
                    .is_err()
                {
                    return;
                }
            }
            let _ = send.finish();
        });
    }
}

/// Requests a single blob by BLAKE3 hash over `BLOB_ALPN`, streaming directly to
/// a staging file on disk and verifying exact byte length + BLAKE3 hash before
/// atomic rename into `LocalBlobStore`. Returns `Ok(true)` if downloaded,
/// `Ok(false)` if the remote peer reported `NotFound`.
pub async fn fetch_blob_from_peer(
    conn: &Connection,
    store: &LocalBlobStore,
    expected_hash: [u8; 32],
    expected_len: u64,
) -> Result<bool> {
    if store.has_blob(&expected_hash) {
        return Ok(true);
    }
    fs::create_dir_all(store.blobs_dir())?;
    let (mut send, mut recv) = conn.open_bi().await?;
    let mut req = [0u8; 33];
    req[0] = BLOB_OP_GET;
    req[1..33].copy_from_slice(&expected_hash);
    timeout(STREAM_IO_TIMEOUT, send.write_all(&req)).await??;
    send.finish()?;

    let mut status = [0u8; 1];
    timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut status)).await??;
    match status[0] {
        STATUS_NOT_FOUND => return Ok(false),
        STATUS_OK => {}
        other => bail!("unexpected blob status byte: {other}"),
    }

    let mut len_buf = [0u8; 8];
    timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut len_buf)).await??;
    let declared_len = u64::from_be_bytes(len_buf);
    ensure!(
        declared_len == expected_len,
        "blob length mismatch: expected {expected_len}, peer sent {declared_len}"
    );

    let tmp = store.blobs_dir().join(format!(".tmp-{}", Uuid::new_v4()));
    let download_res = async {
        let mut dst = File::create(&tmp)?;
        let mut hasher = blake3::Hasher::new();
        let mut buf = vec![0u8; CHUNK_BYTES];
        let mut written = 0u64;
        loop {
            let Some(n) = timeout(STREAM_IO_TIMEOUT, recv.read(&mut buf)).await?? else {
                break;
            };
            written += n as u64;
            ensure!(
                written <= expected_len,
                "peer sent more bytes than declared blob length"
            );
            hasher.update(&buf[..n]);
            dst.write_all(&buf[..n])?;
        }
        dst.flush()?;
        drop(dst);
        ensure!(
            written == expected_len,
            "truncated blob transfer: expected {expected_len}, got {written}"
        );
        let computed = *hasher.finalize().as_bytes();
        ensure!(computed == expected_hash, "blob BLAKE3 verification failed");
        let final_path = store.blob_path(&expected_hash);
        if final_path.exists() {
            let _ = fs::remove_file(&tmp);
        } else {
            fs::rename(&tmp, &final_path)?;
        }
        Ok::<bool, anyhow::Error>(true)
    }
    .await;

    if download_res.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    download_res
}

/// Pushes a locally held blob to a remote peer over `BLOB_ALPN` (streaming disk-to-disk).
/// The remote peer verifies the BLAKE3 digest and returns `STATUS_OK` immediately if it
/// already holds the blob.
pub async fn push_blob_to_peer(
    conn: &Connection,
    store: &LocalBlobStore,
    hash: [u8; 32],
    expected_len: u64,
) -> Result<bool> {
    let path = store.blob_path(&hash);
    let mut file = match File::open(&path) {
        Ok(f) => f,
        Err(_) => return Ok(false),
    };
    let (mut send, mut recv) = conn.open_bi().await?;
    let mut header = [0u8; 41];
    header[0] = BLOB_OP_PUT;
    header[1..33].copy_from_slice(&hash);
    header[33..41].copy_from_slice(&expected_len.to_be_bytes());
    timeout(STREAM_IO_TIMEOUT, send.write_all(&header)).await??;
    let mut buf = vec![0u8; CHUNK_BYTES];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        timeout(STREAM_IO_TIMEOUT, send.write_all(&buf[..n])).await??;
    }
    send.finish()?;
    let mut status = [0u8; 1];
    timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut status)).await??;
    Ok(status[0] == STATUS_OK)
}

/// One-time open-time migration from pre-existing `asset/{uuid}` binary Loro rooms
/// to disk-backed blobs + single-schema `ASSETS_ROOM` metadata (`paths`, `hashes`,
/// `sizes`, `tombstones`). Removes all `asset/{uuid}` checkpoints once migrated.
pub fn migrate_checkpoint_store_if_needed(
    store: &mut CheckpointStore,
    blob_store: &LocalBlobStore,
) -> Result<()> {
    let has_legacy_rooms = store.has_rooms_with_prefix("asset/")?;
    let has_assets_room = store.contains(ASSETS_ROOM)?;
    if !has_legacy_rooms && !has_assets_room {
        return Ok(());
    }

    if has_assets_room {
        let checkpoint = store.load(ASSETS_ROOM)?;
        let paths_val = checkpoint.document.get_map("paths").get_deep_value();
        let hashes_val = checkpoint.document.get_map("hashes").get_deep_value();
        let tombstones_val = checkpoint.document.get_map("tombstones").get_deep_value();

        if let (LoroValue::Map(paths), LoroValue::Map(hashes), LoroValue::Map(tombstones)) =
            (paths_val, hashes_val, tombstones_val)
        {
            let mut mutated = false;
            for (key, _) in paths.iter() {
                if tombstones.contains_key(key) || hashes.contains_key(key) {
                    continue;
                }
                let room = format!("asset/{key}");
                if store.contains(&room)? {
                    let asset_cp = store.load(&room)?;
                    let bytes = match asset_cp.document.get_map("asset").get("data") {
                        Some(loro::ValueOrContainer::Value(LoroValue::Binary(b))) => Some(b),
                        _ => None,
                    };
                    if let Some(bytes) = bytes {
                        let mut cursor = std::io::Cursor::new(bytes.as_slice());
                        let (hash, len) = blob_store.ingest_reader(&mut cursor)?;
                        let hex = blake3::Hash::from_bytes(hash).to_hex().to_string();
                        checkpoint
                            .document
                            .get_map("hashes")
                            .insert(key, hex.as_str())?;
                        checkpoint
                            .document
                            .get_map("sizes")
                            .insert(key, len as i64)?;
                        mutated = true;
                        continue;
                    }
                }
                // No binary payload available for this pre-blob entry; tombstone it so
                // AssetsCatalog::load stays strictly single-schema.
                checkpoint
                    .document
                    .get_map("tombstones")
                    .insert(key, true)?;
                mutated = true;
            }
            if mutated {
                checkpoint.document.commit();
                store.save(ASSETS_ROOM, &checkpoint)?;
            }
        }
    }

    if has_legacy_rooms {
        store.delete_rooms_with_prefix("asset/")?;
    }
    Ok(())
}
