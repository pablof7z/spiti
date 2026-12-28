use std::sync::{Arc, Mutex};

use super::bridge::MacUiCommandBridge;

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
struct RunningServer {
    socket_path: String,
    bound_inode: Option<(u64, u64)>,
    shutdown_tx: Option<tokio::sync::oneshot::Sender<()>>,
    runtime: Option<tokio::runtime::Runtime>,
}

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
fn socket_inode(path: &str) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    std::fs::symlink_metadata(path)
        .ok()
        .map(|meta| (meta.dev(), meta.ino()))
}

/// Local Unix-domain socket command server hosted in `spiti-host` for Mac Catalyst.
#[derive(uniffi::Object)]
pub struct MacHostServer {
    #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
    state: Mutex<Option<RunningServer>>,
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
    _state: Mutex<()>,
}

#[uniffi::export]
impl MacHostServer {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
            state: Mutex::new(None),
            #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
            _state: Mutex::new(()),
        })
    }

    /// Starts listening on `socket_path` (0600 permissions) and dispatches newline-delimited
    /// JSON requests to `bridge`. Safe to call repeatedly; stops any previous listener cleanly.
    pub fn start(&self, socket_path: String, bridge: Arc<dyn MacUiCommandBridge>) -> bool {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            use std::{fs, os::unix::fs::PermissionsExt, path::Path, time::Duration};
            use tokio::{
                io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
                net::UnixListener,
                sync::oneshot,
                time::timeout,
            };

            let Ok(mut guard) = self.state.lock() else {
                return false;
            };
            Self::stop_locked(&mut guard);

            let path = Path::new(&socket_path);
            if let Some(parent) = path.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let _ = fs::remove_file(path);

            let std_listener = match std::os::unix::net::UnixListener::bind(path) {
                Ok(l) => l,
                Err(_) => return false,
            };
            if std_listener.set_nonblocking(true).is_err() {
                let _ = fs::remove_file(path);
                return false;
            }
            let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));

            let runtime = match tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .thread_name("spiti-mac-host")
                .build()
            {
                Ok(rt) => rt,
                Err(_) => {
                    let _ = fs::remove_file(path);
                    return false;
                }
            };

            let listener = {
                let _guard = runtime.enter();
                match UnixListener::from_std(std_listener) {
                    Ok(l) => l,
                    Err(_) => {
                        let _ = fs::remove_file(path);
                        return false;
                    }
                }
            };

            let (shutdown_tx, mut shutdown_rx) = oneshot::channel::<()>();

            runtime.spawn(async move {
                loop {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            break;
                        }
                        accepted = listener.accept() => {
                            let Ok((stream, _)) = accepted else {
                                break;
                            };
                            let bridge = Arc::clone(&bridge);
                            tokio::spawn(async move {
                                let (read_half, mut write_half) = stream.into_split();
                                let mut reader = BufReader::new(read_half);
                                let mut line = String::new();
                                let read_res = timeout(
                                    Duration::from_secs(5),
                                    reader.read_line(&mut line),
                                ).await;
                                let Ok(Ok(n)) = read_res else {
                                    return;
                                };
                                if n == 0 || line.len() > 64 * 1024 {
                                    return;
                                }
                                let trimmed = line.trim();
                                let response_json = if let Ok(val) =
                                    serde_json::from_str::<serde_json::Value>(trimmed)
                                    && val.get("command").and_then(|v| v.as_str()) == Some("ping")
                                {
                                    r#"{"ok":true}"#.to_owned()
                                } else {
                                    bridge.handle_command_json(trimmed.to_owned()).await
                                };
                                let mut bytes = response_json.into_bytes();
                                if !bytes.ends_with(b"\n") {
                                    bytes.push(b'\n');
                                }
                                let _ = write_half.write_all(&bytes).await;
                                let _ = write_half.flush().await;
                            });
                        }
                    }
                }
            });

            *guard = Some(RunningServer {
                bound_inode: socket_inode(&socket_path),
                socket_path,
                shutdown_tx: Some(shutdown_tx),
                runtime: Some(runtime),
            });
            true
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (socket_path, bridge);
            false
        }
    }

    /// Cleanly shuts down the Unix socket listener and unlinks the socket file.
    pub fn stop(&self) {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            if let Ok(mut guard) = self.state.lock() {
                Self::stop_locked(&mut guard);
            }
        }
    }
}

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
impl MacHostServer {
    fn stop_locked(guard: &mut Option<RunningServer>) {
        if let Some(mut srv) = guard.take() {
            if let Some(tx) = srv.shutdown_tx.take() {
                let _ = tx.send(());
            }
            if let Some(rt) = srv.runtime.take() {
                if tokio::runtime::Handle::try_current().is_ok() {
                    rt.shutdown_background();
                } else {
                    rt.shutdown_timeout(std::time::Duration::from_millis(250));
                }
            }
            if srv
                .bound_inode
                .is_none_or(|expected| socket_inode(&srv.socket_path) == Some(expected))
            {
                let _ = std::fs::remove_file(&srv.socket_path);
            }
        }
    }
}

impl Drop for MacHostServer {
    fn drop(&mut self) {
        self.stop();
    }
}
