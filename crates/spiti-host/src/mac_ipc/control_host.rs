use std::sync::{Arc, Mutex};

use super::bridge::{MacUiCommandBridge, UiCommandBridgeSlot, new_ui_command_bridge_slot};

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
struct RunningControlHost {
    _lock: crate::daemon::DaemonLock,
    manager: Arc<crate::daemon::GroupManager>,
    shutdown_tx: Option<tokio::sync::oneshot::Sender<()>>,
    done_rx: Option<std::sync::mpsc::Receiver<()>>,
    runtime: Option<tokio::runtime::Runtime>,
}

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
struct ControlHostState {
    running: Option<RunningControlHost>,
    registered_groups:
        std::collections::BTreeMap<uuid::Uuid, (std::path::PathBuf, std::path::PathBuf)>,
    ui_command_bridge: UiCommandBridgeSlot,
}

#[derive(Debug, uniffi::Error)]
pub enum MacHooksError {
    HostNotRunning { detail: String },
    OperationFailed { detail: String },
}

impl std::fmt::Display for MacHooksError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::HostNotRunning { detail } | Self::OperationFailed { detail } => {
                f.write_str(detail)
            }
        }
    }
}

impl std::error::Error for MacHooksError {}

/// Embedded `ControlRequest` Unix-domain socket host and in-process hook host for
/// Mac Catalyst (`Spiti+.app`).
///
/// Serves the `spiti` CLI protocol (`ls`, `read`, `edit`, `apply`, `prop`, `move`,
/// `watch`, `search`, `presence`, `list-groups`) in-process using the exact same
/// live `LocalNotes` / `CheckpointStore` instances as the Mac UI, and exposes
/// direct in-process UniFFI methods for managing hooks without socket IPC.
#[derive(uniffi::Object)]
pub struct MacControlHostServer {
    #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
    state: Mutex<ControlHostState>,
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
    _state: Mutex<()>,
}

#[uniffi::export]
impl MacControlHostServer {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
            state: Mutex::new(ControlHostState {
                running: None,
                registered_groups: std::collections::BTreeMap::new(),
                ui_command_bridge: new_ui_command_bridge_slot(),
            }),
            #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
            _state: Mutex::new(()),
        })
    }

    /// Registers or clears the in-process Mac UI command bridge so embedded hooks can
    /// dispatch UI-scoped palette commands directly without spawning a subprocess.
    /// Safe to call either before or after `start()`.
    pub fn set_ui_command_bridge(&self, bridge: Option<Arc<dyn MacUiCommandBridge>>) {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            if let Ok(guard) = self.state.lock()
                && let Ok(mut slot) = guard.ui_command_bridge.write()
            {
                *slot = bridge;
            }
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = bridge;
        }
    }

    /// Starts serving `ControlRequest` RPCs on `socket_path` (0660 permissions).
    /// Loads hooks from `config_path` (or `~/.spiti/daemon/config.json`) when present.
    pub fn start(&self, socket_path: String, config_path: Option<String>) -> bool {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            use std::{fs, os::unix::fs::PermissionsExt, path::Path, time::Duration};
            use tokio::{net::UnixListener, sync::oneshot};

            let Ok(mut guard) = self.state.lock() else {
                return false;
            };
            Self::stop_running_locked(&mut guard.running);

            let path = Path::new(&socket_path);
            if let Some(parent) = path.parent() {
                let _ = fs::create_dir_all(parent);
            }

            let loaded_cfg = crate::config::ResolvedConfig::load(
                config_path.as_deref().map(Path::new),
                None,
                Some(path),
            )
            .ok();

            let lock_path = path
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .map(|p| p.join("daemon.lock"))
                .or_else(|| loaded_cfg.as_ref().map(|c| c.lock_path.clone()))
                .unwrap_or_else(|| Path::new("daemon.lock").to_path_buf());
            let daemon_lock = match crate::daemon::DaemonLock::acquire(&lock_path) {
                Ok(lock) => lock,
                Err(_) => return false,
            };

            let _ = fs::remove_file(path);

            let std_listener = match std::os::unix::net::UnixListener::bind(path) {
                Ok(l) => l,
                Err(_) => return false,
            };
            if std_listener.set_nonblocking(true).is_err() {
                let _ = fs::remove_file(path);
                return false;
            }
            let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o660));

            let mut manager = crate::daemon::GroupManager::new_embedded()
                .with_ui_command_bridge_slot(Arc::clone(&guard.ui_command_bridge));
            let (cfg_path, hooks_enabled, hooks, hooks_log_path) = if let Some(cfg) = loaded_cfg {
                (
                    cfg.config_path,
                    cfg.hooks_enabled,
                    cfg.hooks,
                    cfg.hooks_log_path,
                )
            } else {
                let fallback_cfg = config_path
                    .as_deref()
                    .map(std::path::PathBuf::from)
                    .unwrap_or_else(|| {
                        path.parent()
                            .filter(|p| !p.as_os_str().is_empty())
                            .unwrap_or_else(|| Path::new("."))
                            .join("config.json")
                    });
                let fallback_log = fallback_cfg
                    .parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .unwrap_or_else(|| Path::new("."))
                    .join("hooks.log.jsonl");
                (fallback_cfg, true, Vec::new(), fallback_log)
            };
            let error_store = Arc::new(crate::hooks::HookErrorStore::new(
                crate::hooks::hook_errors_path_for_log(&hooks_log_path),
            ));
            let hook_store = Arc::new(crate::hook_store::HookConfigStore::new(
                cfg_path,
                hooks_log_path,
                error_store,
                hooks_enabled,
                hooks,
            ));
            manager = manager.with_hook_store(hook_store);
            let manager = Arc::new(manager);

            let runtime = match tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .thread_name("spiti-mac-ctrl")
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

            // Register any groups that Swift opened before `start()` was called.
            let pre_registered: Vec<_> = guard
                .registered_groups
                .iter()
                .map(|(id, (state, md))| (*id, state.clone(), md.clone()))
                .collect();
            for (group_id, state_path, markdown_dir) in pre_registered {
                let mgr = Arc::clone(&manager);
                let (tx, rx) = std::sync::mpsc::channel();
                runtime.spawn(async move {
                    let res = mgr
                        .register_live_group(group_id, state_path, markdown_dir)
                        .await;
                    let _ = tx.send(res);
                });
                let _ = rx.recv_timeout(Duration::from_secs(5));
            }

            let server = crate::control_socket::ControlSocketServer::from_listener(
                path.to_path_buf(),
                listener,
                Arc::clone(&manager),
            );
            let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
            let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();

            runtime.spawn(async move {
                let _ = server
                    .run_until_shutdown(shutdown_rx, Duration::from_secs(3))
                    .await;
                // `server` is dropped here (before `done_tx.send`) so `ControlSocketServer::drop`
                // owns the single socket unlink before `stop()` returns.
                let _ = done_tx.send(());
            });

            guard.running = Some(RunningControlHost {
                _lock: daemon_lock,
                manager,
                shutdown_tx: Some(shutdown_tx),
                done_rx: Some(done_rx),
                runtime: Some(runtime),
            });
            true
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (socket_path, config_path);
            false
        }
    }

    /// Registers an open group session with the embedded control socket host, sharing its
    /// live in-process `LocalNotes` / `CheckpointStore` when present.
    pub fn register_group(
        &self,
        group_id: String,
        state_path: String,
        markdown_dir: String,
    ) -> bool {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            use std::{path::PathBuf, time::Duration};
            let Ok(uuid) = uuid::Uuid::parse_str(group_id.trim()) else {
                return false;
            };
            let state_pb = PathBuf::from(state_path);
            let md_pb = PathBuf::from(markdown_dir);
            let Ok(mut guard) = self.state.lock() else {
                return false;
            };
            guard
                .registered_groups
                .insert(uuid, (state_pb.clone(), md_pb.clone()));
            let Some(running) = guard.running.as_ref() else {
                return true;
            };
            let Some(runtime) = running.runtime.as_ref() else {
                return false;
            };
            let mgr = Arc::clone(&running.manager);
            let (tx, rx) = std::sync::mpsc::channel();
            runtime.spawn(async move {
                let res = mgr.register_live_group(uuid, state_pb, md_pb).await;
                let _ = tx.send(res.is_ok());
            });
            drop(guard);
            rx.recv_timeout(Duration::from_secs(5)).unwrap_or(false)
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (group_id, state_path, markdown_dir);
            false
        }
    }

    /// Unregisters a closed or removed group session from the embedded control socket host.
    pub fn unregister_group(&self, group_id: String) {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            use std::time::Duration;
            let Ok(uuid) = uuid::Uuid::parse_str(group_id.trim()) else {
                return;
            };
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.registered_groups.remove(&uuid);
            let Some(running) = guard.running.as_ref() else {
                return;
            };
            let Some(runtime) = running.runtime.as_ref() else {
                return;
            };
            let mgr = Arc::clone(&running.manager);
            let (tx, rx) = std::sync::mpsc::channel();
            runtime.spawn(async move {
                mgr.unregister_live_group(uuid).await;
                let _ = tx.send(());
            });
            drop(guard);
            let _ = rx.recv_timeout(Duration::from_secs(2));
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = group_id;
        }
    }

    /// Stops accepting new connections, drains in-flight RPCs, and unlinks the socket file.
    pub fn stop(&self) {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            if let Ok(mut guard) = self.state.lock() {
                Self::stop_running_locked(&mut guard.running);
            }
        }
    }

    /// Returns the current in-process hook status report as JSON.
    pub fn hooks_status_json(&self) -> Result<String, MacHooksError> {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            let manager = self.running_manager()?;
            let store = manager
                .hook_store()
                .ok_or_else(|| MacHooksError::HostNotRunning {
                    detail: "Hooks store is not configured on this host.".into(),
                })?;
            serde_json::to_string(&store.status()).map_err(|err| MacHooksError::OperationFailed {
                detail: err.to_string(),
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            Err(MacHooksError::HostNotRunning {
                detail: "Hooks are only supported on macOS.".into(),
            })
        }
    }

    /// Reloads hooks from disk and activates them in-process, returning `HookApplyOutcome` JSON.
    pub fn hooks_reload_json(&self) -> Result<String, MacHooksError> {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            self.run_hook_async(|manager| async move {
                let store =
                    manager
                        .hook_store()
                        .cloned()
                        .ok_or_else(|| MacHooksError::HostNotRunning {
                            detail: "Hooks store is not configured on this host.".into(),
                        })?;
                let outcome = store.reload_from_disk().await.map_err(|err| {
                    MacHooksError::OperationFailed {
                        detail: format!("{err:#}"),
                    }
                })?;
                serde_json::to_string(&outcome).map_err(|err| MacHooksError::OperationFailed {
                    detail: err.to_string(),
                })
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            Err(MacHooksError::HostNotRunning {
                detail: "Hooks are only supported on macOS.".into(),
            })
        }
    }

    /// Toggles global hooks (`hook_id == None`) or a single hook rule (`hook_id == Some(id)`)
    /// in-process with CAS, returning `HookApplyOutcome` JSON.
    pub fn hook_set_enabled_json(
        &self,
        expected_revision: String,
        hook_id: Option<String>,
        enabled: bool,
    ) -> Result<String, MacHooksError> {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            self.run_hook_async(move |manager| async move {
                let store =
                    manager
                        .hook_store()
                        .cloned()
                        .ok_or_else(|| MacHooksError::HostNotRunning {
                            detail: "Hooks store is not configured on this host.".into(),
                        })?;
                let outcome = store
                    .set_enabled(&expected_revision, hook_id.as_deref(), enabled)
                    .await
                    .map_err(|err| MacHooksError::OperationFailed {
                        detail: format!("{err:#}"),
                    })?;
                serde_json::to_string(&outcome).map_err(|err| MacHooksError::OperationFailed {
                    detail: err.to_string(),
                })
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (expected_revision, hook_id, enabled);
            Err(MacHooksError::HostNotRunning {
                detail: "Hooks are only supported on macOS.".into(),
            })
        }
    }

    /// Saves and activates a hook rule in-process with CAS, returning `HookApplyOutcome` JSON.
    pub fn hook_save_json(
        &self,
        expected_revision: String,
        original_id: Option<String>,
        hook_json: String,
    ) -> Result<String, MacHooksError> {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            let hook: crate::config::HookConfig =
                serde_json::from_str(&hook_json).map_err(|err| MacHooksError::OperationFailed {
                    detail: format!("invalid hook draft: {err}"),
                })?;
            self.run_hook_async(move |manager| async move {
                let store =
                    manager
                        .hook_store()
                        .cloned()
                        .ok_or_else(|| MacHooksError::HostNotRunning {
                            detail: "Hooks store is not configured on this host.".into(),
                        })?;
                let outcome = store
                    .save_hook(&expected_revision, original_id.as_deref(), hook)
                    .await
                    .map_err(|err| MacHooksError::OperationFailed {
                        detail: format!("{err:#}"),
                    })?;
                serde_json::to_string(&outcome).map_err(|err| MacHooksError::OperationFailed {
                    detail: err.to_string(),
                })
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (expected_revision, original_id, hook_json);
            Err(MacHooksError::HostNotRunning {
                detail: "Hooks are only supported on macOS.".into(),
            })
        }
    }

    /// Evaluates an unsaved draft hook against a live note in-process without running
    /// any hook command or plugin action, returning `HookTestMatchOutcome` JSON.
    pub fn hook_test_match_json(
        &self,
        hook_json: String,
        group: Option<String>,
        path: String,
        event: String,
        origin: Option<String>,
    ) -> Result<String, MacHooksError> {
        #[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
        {
            let hook: crate::config::HookConfig =
                serde_json::from_str(&hook_json).map_err(|err| MacHooksError::OperationFailed {
                    detail: format!("invalid hook draft: {err}"),
                })?;
            let event: crate::config::HookEvent =
                serde_json::from_value(serde_json::Value::String(event)).map_err(|err| {
                    MacHooksError::OperationFailed {
                        detail: format!("invalid hook event: {err}"),
                    }
                })?;
            self.run_hook_async(move |manager| async move {
                let outcome = crate::hooks::test_hook_match(
                    &manager,
                    hook,
                    group.as_deref(),
                    &path,
                    event,
                    origin.as_deref(),
                )
                .await
                .map_err(|err| MacHooksError::OperationFailed {
                    detail: format!("{err:#}"),
                })?;
                serde_json::to_string(&outcome).map_err(|err| MacHooksError::OperationFailed {
                    detail: err.to_string(),
                })
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_abi = "macabi")))]
        {
            let _ = (hook_json, group, path, event, origin);
            Err(MacHooksError::HostNotRunning {
                detail: "Hooks are only supported on macOS.".into(),
            })
        }
    }

    /// Returns JSON `{"commands": [...]}` listing all compiled headless plugin commands
    /// in-process (zero Unix socket round-trip).
    pub fn list_commands_json(&self) -> Result<String, MacHooksError> {
        let commands = notes_peer::plugins::PluginRegistry::from_compiled()
            .command_descriptors()
            .map_err(|err| MacHooksError::OperationFailed {
                detail: err.to_string(),
            })?;
        serde_json::to_string(&serde_json::json!({ "commands": commands })).map_err(|err| {
            MacHooksError::OperationFailed {
                detail: err.to_string(),
            }
        })
    }
}

#[cfg(any(target_os = "macos", target_os = "linux", target_abi = "macabi"))]
impl MacControlHostServer {
    fn running_manager(&self) -> Result<Arc<crate::daemon::GroupManager>, MacHooksError> {
        let guard = self
            .state
            .lock()
            .map_err(|_| MacHooksError::HostNotRunning {
                detail: "Spiti+ host lock is poisoned.".into(),
            })?;
        guard
            .running
            .as_ref()
            .map(|r| Arc::clone(&r.manager))
            .ok_or_else(|| MacHooksError::HostNotRunning {
                detail: "Spiti+ local host is not running.".into(),
            })
    }

    fn run_hook_async<F, Fut>(&self, f: F) -> Result<String, MacHooksError>
    where
        F: FnOnce(Arc<crate::daemon::GroupManager>) -> Fut + Send + 'static,
        Fut: std::future::Future<Output = Result<String, MacHooksError>> + Send + 'static,
    {
        use std::time::Duration;
        let guard = self
            .state
            .lock()
            .map_err(|_| MacHooksError::HostNotRunning {
                detail: "Spiti+ host lock is poisoned.".into(),
            })?;
        let running = guard
            .running
            .as_ref()
            .ok_or_else(|| MacHooksError::HostNotRunning {
                detail: "Spiti+ local host is not running.".into(),
            })?;
        let runtime = running
            .runtime
            .as_ref()
            .ok_or_else(|| MacHooksError::HostNotRunning {
                detail: "Spiti+ host runtime is unavailable.".into(),
            })?;
        let manager = Arc::clone(&running.manager);
        let (tx, rx) = std::sync::mpsc::channel();
        let handle = runtime.spawn(async move {
            let _ = tx.send(f(manager).await);
        });
        drop(guard);
        match rx.recv_timeout(Duration::from_secs(15)) {
            Ok(result) => result,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                handle.abort();
                Err(MacHooksError::OperationFailed {
                    detail: "Timed out waiting for hooks operation.".into(),
                })
            }
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                Err(MacHooksError::HostNotRunning {
                    detail: "Spiti+ local host stopped before completing hooks operation.".into(),
                })
            }
        }
    }
    fn stop_running_locked(running: &mut Option<RunningControlHost>) {
        if let Some(mut srv) = running.take() {
            if let Some(tx) = srv.shutdown_tx.take() {
                let _ = tx.send(());
            }
            if let Some(done_rx) = srv.done_rx.take() {
                let _ = done_rx.recv_timeout(std::time::Duration::from_millis(3500));
            }
            if let Some(rt) = srv.runtime.take() {
                let mgr = Arc::clone(&srv.manager);
                let (tx, rx) = std::sync::mpsc::channel();
                rt.spawn(async move {
                    mgr.shutdown_all().await;
                    let _ = tx.send(());
                });
                let _ = rx.recv_timeout(std::time::Duration::from_secs(2));
                if tokio::runtime::Handle::try_current().is_ok() {
                    rt.shutdown_background();
                } else {
                    rt.shutdown_timeout(std::time::Duration::from_millis(250));
                }
            }
        }
    }
}

impl Drop for MacControlHostServer {
    fn drop(&mut self) {
        self.stop();
    }
}
