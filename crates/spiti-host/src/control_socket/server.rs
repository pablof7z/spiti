use std::{
    fs,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::Arc,
};

use anyhow::{Context, Result};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
};

use crate::daemon::GroupManager;

use super::{
    dispatch::dispatch,
    handlers_runtime::dispatch_watch,
    protocol::{ControlRequest, ControlResponse, MAX_RPC_LINE_BYTES},
};

#[cfg(unix)]
pub(super) fn current_euid() -> u32 {
    unsafe extern "C" {
        fn geteuid() -> u32;
    }
    // SAFETY: POSIX `geteuid` has no preconditions and returns the process effective UID.
    unsafe { geteuid() }
}

#[cfg(unix)]
fn socket_inode(path: &Path) -> Option<(u64, u64)> {
    fs::symlink_metadata(path)
        .ok()
        .map(|meta| (meta.dev(), meta.ino()))
}

pub struct ControlSocketServer {
    socket_path: PathBuf,
    listener: UnixListener,
    manager: Arc<GroupManager>,
    #[cfg(unix)]
    allowed_uid: u32,
    #[cfg(unix)]
    bound_inode: Option<(u64, u64)>,
}

impl ControlSocketServer {
    pub fn bind(socket_path: &Path, manager: Arc<GroupManager>) -> Result<Self> {
        if let Some(parent) = socket_path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("create control socket directory {:?}", parent))?;
        }
        if socket_path.exists() {
            let _ = fs::remove_file(socket_path);
        }
        let listener = UnixListener::bind(socket_path)
            .with_context(|| format!("bind control socket {:?}", socket_path))?;
        fs::set_permissions(socket_path, fs::Permissions::from_mode(0o660))
            .with_context(|| format!("chmod control socket {:?}", socket_path))?;
        Ok(Self {
            #[cfg(unix)]
            bound_inode: socket_inode(socket_path),
            socket_path: socket_path.to_owned(),
            listener,
            manager,
            #[cfg(unix)]
            allowed_uid: current_euid(),
        })
    }

    pub fn from_listener(
        socket_path: PathBuf,
        listener: UnixListener,
        manager: Arc<GroupManager>,
    ) -> Self {
        #[cfg(unix)]
        let bound_inode = socket_inode(&socket_path);
        Self {
            socket_path,
            listener,
            manager,
            #[cfg(unix)]
            allowed_uid: current_euid(),
            #[cfg(unix)]
            bound_inode,
        }
    }

    #[cfg(all(unix, test))]
    pub fn with_allowed_uid(mut self, uid: u32) -> Self {
        self.allowed_uid = uid;
        self
    }

    pub async fn run(self) -> Result<()> {
        let (_shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
        self.run_until_shutdown(shutdown_rx, std::time::Duration::ZERO)
            .await
    }

    /// Runs the accept loop until `shutdown_rx` fires, then cancels long-lived watch
    /// connections, stops accepting new connections, and drains in-flight RPCs for up
    /// to `drain_timeout` before returning.
    pub async fn run_until_shutdown(
        self,
        mut shutdown_rx: tokio::sync::oneshot::Receiver<()>,
        drain_timeout: std::time::Duration,
    ) -> Result<()> {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let active = Arc::new(AtomicUsize::new(0));
        let drained = Arc::new(tokio::sync::Notify::new());
        let (server_cancel_tx, server_cancel_rx) = tokio::sync::watch::channel(false);

        loop {
            tokio::select! {
                _ = &mut shutdown_rx => {
                    let _ = server_cancel_tx.send(true);
                    break;
                }
                accepted = self.listener.accept() => {
                    let Ok((stream, _)) = accepted else {
                        let _ = server_cancel_tx.send(true);
                        break;
                    };
                    let manager = self.manager.clone();
                    let active_bg = active.clone();
                    let drained_bg = drained.clone();
                    let cancel_rx = server_cancel_rx.clone();
                    #[cfg(unix)]
                    let allowed_uid = self.allowed_uid;
                    active_bg.fetch_add(1, Ordering::AcqRel);
                    tokio::spawn(async move {
                        let _ = handle_connection(
                            stream,
                            manager,
                            cancel_rx,
                            #[cfg(unix)]
                            allowed_uid,
                        )
                        .await;
                        if active_bg.fetch_sub(1, Ordering::AcqRel) == 1 {
                            drained_bg.notify_waiters();
                        }
                    });
                }
            }
        }

        let _ = tokio::time::timeout(drain_timeout, async {
            loop {
                // Register interest BEFORE checking `active` to avoid missed-notify races.
                let notified = drained.notified();
                if active.load(Ordering::Acquire) == 0 {
                    break;
                }
                notified.await;
            }
        })
        .await;
        Ok(())
    }
}

impl Drop for ControlSocketServer {
    fn drop(&mut self) {
        #[cfg(unix)]
        {
            if let Some(expected) = self.bound_inode {
                if socket_inode(&self.socket_path) != Some(expected) {
                    return;
                }
            }
        }
        let _ = fs::remove_file(&self.socket_path);
    }
}

async fn handle_connection(
    stream: UnixStream,
    manager: Arc<GroupManager>,
    server_cancel_rx: tokio::sync::watch::Receiver<bool>,
    #[cfg(unix)] allowed_uid: u32,
) -> Result<()> {
    #[cfg(unix)]
    {
        let authorized = stream
            .peer_cred()
            .ok()
            .is_some_and(|cred| cred.uid() == allowed_uid);
        if !authorized {
            let mut stream = stream;
            let resp = ControlResponse::Error {
                ok: false,
                error: "unauthorized".into(),
                message: "peer account is not authorized to access this Spiti host".into(),
            };
            let mut encoded = serde_json::to_vec(&resp)?;
            encoded.push(b'\n');
            let _ = stream.write_all(&encoded).await;
            let _ = stream.shutdown().await;
            return Ok(());
        }
    }

    let (read_half, mut write_half) = stream.into_split();
    let mut reader = BufReader::new(read_half);
    let mut line = Vec::new();
    let read = match read_bounded_line(&mut reader, &mut line, MAX_RPC_LINE_BYTES).await {
        Ok(0) => return Ok(()),
        Ok(n) => n,
        Err(err) => {
            let resp = ControlResponse::Error {
                ok: false,
                error: "invalid_request".into(),
                message: err.to_string(),
            };
            let mut payload = serde_json::to_vec(&resp)?;
            payload.push(b'\n');
            let _ = write_half.write_all(&payload).await;
            let _ = write_half.flush().await;
            return Ok(());
        }
    };
    let _ = read;
    let response = match serde_json::from_slice::<ControlRequest>(&line) {
        Ok(ControlRequest::Watch {
            group,
            path,
            ignore_agent_edits,
            timeout_secs,
        }) => {
            let (cancel_tx, cancel_rx) = tokio::sync::watch::channel(false);
            let mut watch_shutdown_rx = server_cancel_rx.clone();
            let disconnect_task = tokio::spawn(async move {
                let mut buf = [0u8; 1];
                tokio::select! {
                    _ = tokio::io::AsyncReadExt::read(&mut reader, &mut buf) => {}
                    _ = watch_shutdown_rx.wait_for(|v| *v) => {}
                }
                let _ = cancel_tx.send(true);
            });
            let resp = dispatch_watch(
                group,
                path,
                ignore_agent_edits,
                timeout_secs,
                &manager,
                cancel_rx,
            )
            .await;
            disconnect_task.abort();
            if *server_cancel_rx.borrow() {
                return Ok(());
            }
            resp
        }
        Ok(req @ ControlRequest::UiCommand { .. }) => {
            let mut ui_shutdown_rx = server_cancel_rx.clone();
            tokio::select! {
                biased;
                _ = ui_shutdown_rx.wait_for(|v| *v) => return Ok(()),
                resp = dispatch(req, &manager) => resp,
            }
        }
        Ok(req) => dispatch(req, &manager).await,
        Err(err) => ControlResponse::Error {
            ok: false,
            error: "invalid_request".into(),
            message: err.to_string(),
        },
    };
    let mut payload = serde_json::to_vec(&response)?;
    payload.push(b'\n');
    write_half.write_all(&payload).await?;
    write_half.flush().await?;
    Ok(())
}

async fn read_bounded_line(
    reader: &mut BufReader<tokio::net::unix::OwnedReadHalf>,
    buf: &mut Vec<u8>,
    max_bytes: usize,
) -> Result<usize> {
    let mut total = 0usize;
    loop {
        let available = reader.fill_buf().await?;
        if available.is_empty() {
            return Ok(total);
        }
        if let Some(pos) = available.iter().position(|&b| b == b'\n') {
            let chunk = &available[..pos];
            if total + chunk.len() > max_bytes {
                anyhow::bail!("control RPC line exceeds limit");
            }
            buf.extend_from_slice(chunk);
            total += chunk.len() + 1;
            reader.consume(pos + 1);
            return Ok(total);
        }
        let len = available.len();
        if total + len > max_bytes {
            anyhow::bail!("control RPC line exceeds limit");
        }
        buf.extend_from_slice(available);
        total += len;
        reader.consume(len);
    }
}
