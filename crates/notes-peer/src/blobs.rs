use std::{
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use iroh::{Endpoint, EndpointAddr, EndpointId, endpoint::Connection};
use tokio::time::timeout;
use uuid::Uuid;

use crate::workspace_path::AssetPath;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BlobOp {
    Get,
    Put,
}

const BLOB_OP_GET: u8 = 0x01;
const BLOB_OP_PUT: u8 = 0x02;
const STATUS_OK: u8 = 0x00;
const STATUS_NOT_FOUND: u8 = 0x01;
const STATUS_REJECTED: u8 = 0x02;
const CHUNK_BYTES: usize = 64 * 1024;
const STREAM_IO_TIMEOUT: Duration = Duration::from_secs(30);
const BLOB_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// Disk-backed, content-addressed blob storage (BLAKE3) with ephemeral
/// on-demand hardlink views for OS viewers (`QLPreviewController`,
/// `AVAudioPlayer`, Android `FileProvider`).
#[derive(Clone, Debug)]
pub struct LocalBlobStore {
    blobs_dir: PathBuf,
}

impl LocalBlobStore {
    pub fn for_state_path(state_path: &Path) -> Self {
        let root = state_path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        Self::new(root.join("blobs"))
    }

    pub fn new(blobs_dir: PathBuf) -> Self {
        Self { blobs_dir }
    }

    pub fn blobs_dir(&self) -> &Path {
        &self.blobs_dir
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

    /// Materializes a verified blob as an ephemeral filename-preserving hard-link
    /// (with streaming copy fallback) under `<blobs_dir>/../.views/<hex>/<file_name>`
    /// so OS viewers (including Android `FileProvider` scoped to `files/spiti/`) receive
    /// the exact filename and extension without maintaining a persistent `attachments/`
    /// mirror tree. Returns `Ok(None)` if the blob is not yet present locally.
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
        let hex = blake3::Hash::from_bytes(*hash).to_hex().to_string();
        let file_name = Path::new(asset_path.as_str())
            .file_name()
            .unwrap_or_else(|| std::ffi::OsStr::new("attachment"));
        let state_root = self
            .blobs_dir
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        let preview_dir = state_root.join(".views").join(&hex);
        let target = preview_dir.join(file_name);
        fs::create_dir_all(&preview_dir)?;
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
            let tmp = preview_dir.join(format!(".tmp-{}", Uuid::new_v4()));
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

/// Connects using the blob v2 protocol (`BLOB_ALPN_V2`).
pub async fn connect_blob(endpoint: &Endpoint, address: EndpointAddr) -> Result<Connection> {
    use crate::transport::BLOB_ALPN_V2;

    Ok(timeout(
        BLOB_CONNECT_TIMEOUT,
        endpoint.connect(address, BLOB_ALPN_V2),
    )
    .await??)
}

/// Serves incoming blob streams on an already-authorized peer connection.
/// Streams blobs directly from disk in 64 KiB chunks with no size cap.
/// `authorize` gates both `BlobOp::Get` and `BlobOp::Put` per hash, and `on_blob_stored`
/// is invoked whenever a new blob is persisted via `BlobOp::Put`.
pub async fn serve_blob_connection(
    conn: Connection,
    store: LocalBlobStore,
    authorize: Arc<dyn Fn(EndpointId, BlobOp, [u8; 32]) -> bool + Send + Sync>,
    on_blob_stored: Arc<dyn Fn([u8; 32]) + Send + Sync>,
) {
    let remote = conn.remote_id();
    loop {
        let Ok((mut send, mut recv)) = conn.accept_bi().await else {
            break;
        };
        let store = store.clone();
        let authorize = authorize.clone();
        let on_blob_stored = on_blob_stored.clone();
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
                if !authorize(remote, BlobOp::Put, hash) {
                    let _ = send.write_all(&[STATUS_REJECTED]).await;
                    let _ = send.finish();
                    return;
                }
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
                if send.write_all(&[STATUS_NOT_FOUND]).await.is_err() {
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
                    let stored_new = if final_path.exists() {
                        let _ = fs::remove_file(&tmp);
                        false
                    } else {
                        fs::rename(&tmp, &final_path)?;
                        true
                    };
                    Ok::<bool, anyhow::Error>(stored_new)
                }
                .await;
                let ok = match ok {
                    Ok(stored_new) => {
                        if stored_new {
                            on_blob_stored(hash);
                        }
                        true
                    }
                    Err(_) => {
                        let _ = fs::remove_file(&tmp);
                        false
                    }
                };
                let _ = send
                    .write_all(&[if ok { STATUS_OK } else { STATUS_REJECTED }])
                    .await;
                let _ = send.finish();
                return;
            }

            if op != BLOB_OP_GET {
                return;
            }
            if !authorize(remote, BlobOp::Get, hash) {
                let _ = send.write_all(&[STATUS_REJECTED]).await;
                let _ = send.finish();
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
        STATUS_REJECTED => bail!("blob request rejected"),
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

/// Pushes a locally held blob over `BLOB_ALPN_V2` with presence preflight.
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
    let mut status = [0u8; 1];
    timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut status)).await??;
    match status[0] {
        STATUS_OK => return Ok(true),
        STATUS_NOT_FOUND => {}
        _ => return Ok(false),
    }
    let mut buf = vec![0u8; CHUNK_BYTES];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        timeout(STREAM_IO_TIMEOUT, send.write_all(&buf[..n])).await??;
    }
    send.finish()?;
    timeout(STREAM_IO_TIMEOUT, recv.read_exact(&mut status)).await??;
    Ok(status[0] == STATUS_OK)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transport::{BLOB_ALPN_V2, PeerNetwork};
    use anyhow::Context;
    use iroh::SecretKey;
    use tempfile::tempdir;

    #[tokio::test]
    async fn existing_blob_sends_no_payload_body() -> Result<()> {
        let temp = tempdir()?;
        let sender_store = LocalBlobStore::new(temp.path().join("sender-blobs"));
        let payload = vec![0x5a; 1024 * 1024];
        let (hash, len) = sender_store.ingest_reader(&mut payload.as_slice())?;
        let sender = PeerNetwork::Loopback.bind(SecretKey::generate(), 0).await?;
        let receiver = PeerNetwork::Loopback.bind(SecretKey::generate(), 0).await?;
        let accepted = async {
            Ok::<_, anyhow::Error>(receiver.accept().await.context("receiver closed")?.await?)
        };
        let connect =
            async { Ok::<_, anyhow::Error>(sender.connect(receiver.addr(), BLOB_ALPN_V2).await?) };
        let (outbound, inbound) = tokio::try_join!(connect, accepted)?;

        let received_payload = tokio::spawn(async move {
            let (mut response, mut request) = inbound.accept_bi().await?;
            let mut header = [0u8; 41];
            request.read_exact(&mut header).await?;
            response.write_all(&[STATUS_OK]).await?;
            response.finish()?;
            let mut received = 0usize;
            let mut buf = [0u8; CHUNK_BYTES];
            loop {
                match request.read(&mut buf).await {
                    Ok(Some(n)) => received += n,
                    Ok(None) | Err(_) => break,
                }
            }
            Ok::<_, anyhow::Error>(received)
        });

        assert!(push_blob_to_peer(&outbound, &sender_store, hash, len).await?);
        assert_eq!(received_payload.await??, 0);
        sender.close().await;
        receiver.close().await;
        Ok(())
    }

    #[tokio::test]
    async fn missing_blob_streams_and_verifies_before_install() -> Result<()> {
        let temp = tempdir()?;
        let sender_store = LocalBlobStore::new(temp.path().join("sender-blobs"));
        let receiver_store = LocalBlobStore::new(temp.path().join("receiver-blobs"));
        let payload = vec![0x3c; 512 * 1024];
        let (hash, len) = sender_store.ingest_reader(&mut payload.as_slice())?;
        let sender = PeerNetwork::Loopback.bind(SecretKey::generate(), 0).await?;
        let receiver = PeerNetwork::Loopback.bind(SecretKey::generate(), 0).await?;
        let accepted = async {
            Ok::<_, anyhow::Error>(receiver.accept().await.context("receiver closed")?.await?)
        };
        let connect =
            async { Ok::<_, anyhow::Error>(sender.connect(receiver.addr(), BLOB_ALPN_V2).await?) };
        let (outbound, inbound) = tokio::try_join!(connect, accepted)?;
        let receiver_task = tokio::spawn(serve_blob_connection(
            inbound,
            receiver_store.clone(),
            Arc::new(|_, _, _| true),
            Arc::new(|_| {}),
        ));

        assert!(push_blob_to_peer(&outbound, &sender_store, hash, len).await?);
        assert_eq!(fs::read(receiver_store.blob_path(&hash))?, payload);

        drop(outbound);
        sender.close().await;
        receiver.close().await;
        receiver_task.await?;
        Ok(())
    }
}
