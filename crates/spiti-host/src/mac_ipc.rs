//! Shared Rust Unix-domain socket IPC server for Mac Catalyst (`Spiti+.app`).
//!
//! Replaces `MacAppCommandServer.swift` so both `spiti headless` and `Spiti+.app`
//! run their local IPC server on Tokio in `spiti-host`. On plain iOS targets
//! (`target_os = "ios"` without `target_abi = "macabi"`), exports compile as
//! no-op stubs so Apple UniFFI Swift bindings remain identical across all slices.

use std::sync::{Arc, Mutex};

/// Foreign async callback implemented by Swift (`WorkspacePool`) to execute
/// Mac UI commands (`list-commands`, `navigate`, `run`) on `@MainActor`.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait MacUiCommandBridge: Send + Sync {
    async fn handle_command_json(&self, request_json: String) -> String;
}

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
struct RunningServer {
    socket_path: String,
    shutdown_tx: Option<tokio::sync::oneshot::Sender<()>>,
    runtime: Option<tokio::runtime::Runtime>,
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
            let _ = std::fs::remove_file(&srv.socket_path);
        }
    }
}

impl Drop for MacHostServer {
    fn drop(&mut self) {
        self.stop();
    }
}

#[cfg(all(
    test,
    any(target_os = "macos", target_os = "linux", target_abi = "macabi")
))]
mod tests {
    use super::*;
    use tokio::{
        io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
        net::UnixStream,
    };

    struct EchoBridge;

    #[async_trait::async_trait]
    impl MacUiCommandBridge for EchoBridge {
        async fn handle_command_json(&self, request_json: String) -> String {
            serde_json::json!({ "ok": true, "result": request_json }).to_string()
        }
    }

    #[tokio::test]
    async fn mac_host_server_serves_ping_forwards_commands_and_cleans_up_socket_on_stop() {
        let dir = tempfile::TempDir::new().unwrap();
        let sock = dir.path().join("spiti.sock");
        let server = MacHostServer::new();
        assert!(server.start(sock.to_string_lossy().into_owned(), Arc::new(EchoBridge)));
        assert!(sock.exists());

        // 1. `ping` answered directly by Rust host.
        let mut s1 = UnixStream::connect(&sock).await.unwrap();
        s1.write_all(b"{\"command\":\"ping\"}\n").await.unwrap();
        let mut line = String::new();
        BufReader::new(s1).read_line(&mut line).await.unwrap();
        assert_eq!(line.trim(), r#"{"ok":true}"#);

        // 2. Other commands forwarded to bridge.
        let mut s2 = UnixStream::connect(&sock).await.unwrap();
        s2.write_all(b"{\"command\":\"list-commands\"}\n")
            .await
            .unwrap();
        let mut line2 = String::new();
        BufReader::new(s2).read_line(&mut line2).await.unwrap();
        let val: serde_json::Value = serde_json::from_str(&line2).unwrap();
        assert_eq!(val["ok"], true);
        assert_eq!(val["result"], r#"{"command":"list-commands"}"#);

        // 3. `stop()` cleanly unlinks socket file (no stale socket left behind).
        server.stop();
        assert!(!sock.exists());
    }
}
