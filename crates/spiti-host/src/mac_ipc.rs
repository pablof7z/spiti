//! Shared Rust Unix-domain socket IPC server for Mac Catalyst (`Spiti+.app`).
//!
//! Replaces `MacAppCommandServer.swift` so both `spiti headless` and `Spiti+.app`
//! run their local IPC server on Tokio in `spiti-host`. On plain iOS targets
//! (`target_os = "ios"` without `target_abi = "macabi"`), exports compile as
//! no-op stubs so Apple UniFFI Swift bindings remain identical across all slices.

use std::{
    collections::{BTreeMap, BTreeSet, btree_map::Entry},
    sync::{Arc, Mutex, RwLock},
};

use notes_peer::plugins::spiti_plugin_api::{CommandDescriptor, CommandInvocationContext};
use serde::{Deserialize, Serialize};

/// Foreign async callback implemented by Swift (`WorkspacePool`) to execute
/// Mac UI commands (`list-commands`, `navigate`, `run`) on `@MainActor`.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait MacUiCommandBridge: Send + Sync {
    async fn handle_command_json(&self, request_json: String) -> String;
}

/// Shared, interior-mutable slot holding an optional in-process `MacUiCommandBridge`.
/// Cloned across `MacControlHostServer`, `GroupManager`, and `HookWatcher` so bridge
/// registration works regardless of startup order.
pub type UiCommandBridgeSlot = Arc<RwLock<Option<Arc<dyn MacUiCommandBridge>>>>;

/// Creates an empty `UiCommandBridgeSlot`.
pub fn new_ui_command_bridge_slot() -> UiCommandBridgeSlot {
    Arc::new(RwLock::new(None))
}

/// Typed `params` payload for `{"command":"run","params":{...}}` sent to `MacUiCommandBridge`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacUiRunParams {
    pub id: String,
    pub activate: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_group_id: Option<uuid::Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invocation_context: Option<CommandInvocationContext>,
    #[serde(default, skip_serializing_if = "serde_json::Map::is_empty")]
    pub arguments: serde_json::Map<String, serde_json::Value>,
}

/// Typed wire request envelope sent to `MacUiCommandBridge::handle_command_json`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacUiCommandRequest<P> {
    pub command: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub params: Option<P>,
}

/// Typed wire response returned by `MacUiCommandBridge::handle_command_json`.
#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
pub struct MacUiCommandResponse {
    pub ok: bool,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub result: Option<serde_json::Value>,
    #[serde(default)]
    pub commands: Option<Vec<CommandDescriptor>>,
    #[serde(default)]
    pub unavailable: bool,
}

pub const DUPLICATE_COMMAND_OWNER_REASON: &str =
    "This command has multiple registrations across the daemon and Mac app catalogs.";

/// Keep one display entry per ID and remove ambiguous commands from execution.
pub fn merge_command_catalogs(
    commands: impl IntoIterator<Item = CommandDescriptor>,
) -> (Vec<CommandDescriptor>, BTreeSet<String>) {
    let mut by_id = BTreeMap::new();
    let mut collisions = BTreeSet::new();
    for command in commands {
        match by_id.entry(command.id.clone()) {
            Entry::Vacant(entry) => {
                entry.insert(command);
            }
            Entry::Occupied(mut entry) => {
                collisions.insert(command.id);
                let descriptor = entry.get_mut();
                descriptor.available = false;
                descriptor.unavailable_reason = Some(DUPLICATE_COMMAND_OWNER_REASON.to_owned());
            }
        }
    }
    (by_id.into_values().collect(), collisions)
}

/// Apply the same ownership policy in the Mac Hooks settings command picker.
#[uniffi::export]
pub fn merge_command_catalogs_json(commands_json: String) -> Result<String, MacHooksError> {
    let commands = serde_json::from_str::<Vec<CommandDescriptor>>(&commands_json);
    commands
        .and_then(|commands| serde_json::to_string(&merge_command_catalogs(commands).0))
        .map_err(|error| MacHooksError::OperationFailed {
            detail: error.to_string(),
        })
}

pub async fn list_ui_commands(
    bridge: &dyn MacUiCommandBridge,
) -> Result<Vec<CommandDescriptor>, String> {
    let response = bridge
        .handle_command_json(
            r#"{"command":"list-commands","params":{"include_dynamic_parameters":false}}"#.into(),
        )
        .await;
    let response = serde_json::from_str::<MacUiCommandResponse>(&response)
        .map_err(|err| format!("invalid UI command catalog JSON: {err}"))?;
    if !response.ok {
        return Err(response
            .error
            .unwrap_or_else(|| "The Mac app rejected command discovery.".to_owned()));
    }
    response
        .commands
        .ok_or_else(|| "The Mac app returned no command catalog.".to_owned())
}

/// Dispatches a typed `run` command in-process through `MacUiCommandBridge`.
pub async fn dispatch_ui_run_command(
    bridge: &dyn MacUiCommandBridge,
    params: MacUiRunParams,
) -> Result<MacUiCommandResponse, String> {
    let request = MacUiCommandRequest {
        command: "run".to_owned(),
        params: Some(params),
    };
    let request_json = serde_json::to_string(&request)
        .map_err(|err| format!("serialize UI run request: {err}"))?;
    let response_json = bridge.handle_command_json(request_json).await;
    serde_json::from_str::<MacUiCommandResponse>(&response_json)
        .map_err(|err| format!("invalid UI command response JSON: {err}"))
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

    #[tokio::test]
    async fn mac_control_host_serves_shared_live_local_notes_and_cleans_up_on_stop() {
        let dir = tempfile::TempDir::new().unwrap();
        let state_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("notes");
        let sock = dir.path().join("control.sock");
        let group_id = uuid::Uuid::new_v4();

        // Simulate Swift's WorkspaceStore opening LocalNotes first.
        let ui_peer = notes_peer::LocalNotes::open(state_path.to_string_lossy().into_owned())
            .expect("open ui LocalNotes");
        ui_peer
            .create_group("Personal".to_owned(), "Test".to_owned(), true)
            .unwrap();
        assert!(
            ui_peer
                .create_note_if_absent(
                    "Inbox.md".to_owned(),
                    "# Inbox\nhello from UI\n".to_owned(),
                )
                .unwrap()
                .saved
        );
        let rev_before = ui_peer.sync_snapshot().data_revision;

        // Start embedded control host and register the live group.
        let host = MacControlHostServer::new();
        assert!(host.start(sock.to_string_lossy().into_owned(), None));
        assert!(host.register_group(
            group_id.to_string(),
            state_path.to_string_lossy().into_owned(),
            md_dir.to_string_lossy().into_owned(),
        ));

        // 1. ListGroups over Unix socket returns the registered group.
        let mut s1 = UnixStream::connect(&sock).await.unwrap();
        s1.write_all(b"{\"op\":\"list_groups\"}\n").await.unwrap();
        let mut resp1 = String::new();
        BufReader::new(s1).read_line(&mut resp1).await.unwrap();
        let val1: serde_json::Value = serde_json::from_str(&resp1).unwrap();
        assert_eq!(val1["ok"], true);
        let groups = val1["groups"].as_array().unwrap();
        assert_eq!(groups.len(), 1);
        assert_eq!(groups[0]["id"], group_id.to_string());
        assert_eq!(groups[0]["name"], "Personal");

        // 2. List notes over Unix socket sees the UI-created note immediately.
        let mut s2 = UnixStream::connect(&sock).await.unwrap();
        s2.write_all(b"{\"op\":\"list\",\"group\":\"personal\"}\n")
            .await
            .unwrap();
        let mut resp2 = String::new();
        BufReader::new(s2).read_line(&mut resp2).await.unwrap();
        let val2: serde_json::Value = serde_json::from_str(&resp2).unwrap();
        assert_eq!(val2["ok"], true);
        let notes = val2["notes"].as_array().unwrap();
        assert!(
            notes.iter().any(|n| n["path"] == "/Inbox"),
            "expected /Inbox in list response: {notes:?}"
        );

        // 3. Write via ControlRequest::TreeEdit is immediately visible in `ui_peer`
        //    and bumps `data_revision` so co-hosted UI observers reload immediately.
        let mut s3 = UnixStream::connect(&sock).await.unwrap();
        s3.write_all(
            b"{\"op\":\"tree_edit\",\"group\":\"personal\",\"patches\":{\"/from-cli\":{\"content\":\"# From CLI\\nshared store\\n\"}}}\n",
        )
        .await
        .unwrap();
        let mut resp3 = String::new();
        BufReader::new(s3).read_line(&mut resp3).await.unwrap();
        let val3: serde_json::Value = serde_json::from_str(&resp3).unwrap();
        assert_eq!(val3["ok"], true, "tree_edit response: {resp3}");

        let ui_paths: Vec<String> = ui_peer
            .notes()
            .unwrap()
            .into_iter()
            .map(|n| n.path)
            .collect();
        assert!(
            ui_paths.iter().any(|p| p.contains("from-cli")),
            "UI peer should immediately see CLI edit via shared CheckpointStore: {ui_paths:?}"
        );
        assert!(
            ui_peer.sync_snapshot().data_revision > rev_before,
            "CLI edit must bump shared SyncHub data_revision for co-hosted UI reload"
        );

        // 4. `stop()` unlinks socket and leaves UI peer operational.
        host.stop();
        assert!(!sock.exists());
        assert!(ui_peer.notes().is_ok());
    }

    #[tokio::test]
    async fn mac_control_host_manages_hooks_in_process_without_socket_rpcs() {
        use std::os::unix::fs::PermissionsExt;

        let dir = tempfile::TempDir::new().unwrap();
        let state_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("notes");
        let sock = dir.path().join("control.sock");
        let cfg_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        let group_id = uuid::Uuid::new_v4();

        let ui_peer = notes_peer::LocalNotes::open(state_path.to_string_lossy().into_owned())
            .expect("open ui LocalNotes");
        ui_peer
            .create_group("Personal".to_owned(), "Test".to_owned(), true)
            .unwrap();
        assert!(
            ui_peer
                .create_note_if_absent(
                    "notes/sample.md".to_owned(),
                    "---\nstatus: in-progress\n---\n\n# Sample\n".to_owned(),
                )
                .unwrap()
                .saved
        );

        let initial_hook = serde_json::json!([{
            "id": "demo-hook",
            "enabled": true,
            "group": "personal",
            "events": ["note.saved"],
            "paths": ["notes/**"],
            "ignore_local": true,
            "ignore_agent_edits": true,
            "debounce_secs": 5,
            "timeout_secs": 30,
            "command": ["/bin/true"]
        }]);
        std::fs::write(
            &hooks_path,
            serde_json::to_vec_pretty(&initial_hook).unwrap(),
        )
        .unwrap();

        let host = MacControlHostServer::new();
        assert!(host.start(
            sock.to_string_lossy().into_owned(),
            Some(cfg_path.to_string_lossy().into_owned()),
        ));
        assert!(host.register_group(
            group_id.to_string(),
            state_path.to_string_lossy().into_owned(),
            md_dir.to_string_lossy().into_owned(),
        ));

        // 1. In-process status returns the configured hook with no socket_path or host_kind fields.
        let status: serde_json::Value =
            serde_json::from_str(&host.hooks_status_json().unwrap()).unwrap();
        assert!(status.get("socket_path").is_none());
        assert!(status.get("host_kind").is_none());
        let rev = status["active_revision"].as_str().unwrap().to_owned();
        assert_eq!(status["hooks"][0]["config"]["id"], "demo-hook");

        // 2. Toggle rule in-process.
        let toggled: serde_json::Value = serde_json::from_str(
            &host
                .hook_set_enabled_json(rev, Some("demo-hook".into()), false)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(toggled["activated"], true);
        assert_eq!(toggled["status"]["hooks"][0]["effective_enabled"], false);

        // 3. Save hook in-process and reload from disk after an external edit.
        let rev2 = toggled["status"]["active_revision"]
            .as_str()
            .unwrap()
            .to_owned();
        let edited_hook = serde_json::json!({
            "id": "demo-hook",
            "enabled": true,
            "group": "personal",
            "events": ["note.saved"],
            "paths": ["notes/**"],
            "ignore_local": true,
            "ignore_agent_edits": true,
            "debounce_secs": 11,
            "timeout_secs": 30,
            "command": ["/bin/echo", "arg with spaces"]
        })
        .to_string();
        let saved: serde_json::Value = serde_json::from_str(
            &host
                .hook_save_json(rev2, Some("demo-hook".into()), edited_hook)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(saved["saved"], true);
        assert_eq!(saved["activated"], true);
        assert_eq!(saved["status"]["hooks"][0]["config"]["debounce_secs"], 11);

        let disk_hook = serde_json::json!([{
            "id": "demo-hook",
            "enabled": true,
            "group": "personal",
            "events": ["note.saved"],
            "paths": ["notes/**"],
            "ignore_local": true,
            "ignore_agent_edits": true,
            "debounce_secs": 22,
            "timeout_secs": 30,
            "command": ["/bin/true"]
        }]);
        std::fs::write(&hooks_path, serde_json::to_vec_pretty(&disk_hook).unwrap()).unwrap();
        let reloaded: serde_json::Value =
            serde_json::from_str(&host.hooks_reload_json().unwrap()).unwrap();
        assert_eq!(reloaded["activated"], true);
        assert_eq!(
            reloaded["status"]["hooks"][0]["config"]["debounce_secs"],
            22
        );

        // 4. Test-match unsaved draft in-process never launches the hook executable.
        let marker = dir.path().join("must-not-exist.marker");
        let script = dir.path().join("touch-marker.sh");
        std::fs::write(&script, format!("#!/bin/sh\ntouch {}\n", marker.display())).unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();

        let draft = serde_json::json!({
            "id": "draft-only",
            "enabled": true,
            "group": "personal",
            "events": ["note.saved"],
            "paths": ["notes/**"],
            "ignore_local": true,
            "ignore_agent_edits": true,
            "debounce_secs": 0,
            "timeout_secs": 30,
            "command": [script.to_string_lossy()]
        })
        .to_string();

        let matched: serde_json::Value = serde_json::from_str(
            &host
                .hook_test_match_json(
                    draft.clone(),
                    Some("personal".into()),
                    "/notes/sample".into(),
                    "note.saved".into(),
                    Some("human_ui".into()),
                )
                .unwrap(),
        )
        .unwrap();
        assert_eq!(matched["matched"], true, "{matched}");

        let loopback: serde_json::Value = serde_json::from_str(
            &host
                .hook_test_match_json(
                    draft.clone(),
                    Some("personal".into()),
                    "/notes/sample".into(),
                    "note.saved".into(),
                    Some("hook_loopback".into()),
                )
                .unwrap(),
        )
        .unwrap();
        assert_eq!(loopback["matched"], false, "{loopback}");
        assert!(
            !marker.exists(),
            "hook_test_match_json must never launch the hook executable"
        );

        // 5. Invalid JSON / event errors map to OperationFailed.
        assert!(matches!(
            host.hook_save_json("rev".into(), None, "{not-json".into()),
            Err(MacHooksError::OperationFailed { .. })
        ));
        assert!(matches!(
            host.hook_test_match_json(
                draft,
                Some("personal".into()),
                "/notes/sample".into(),
                "note.bogus".into(),
                None,
            ),
            Err(MacHooksError::OperationFailed { .. })
        ));

        // 6. Socket rejects all 5 removed hook RPC ops.
        for payload in [
            r#"{"op":"hooks_status"}"#,
            r#"{"op":"hooks_reload"}"#,
            r#"{"op":"hook_set_enabled","expected_revision":"r","enabled":false}"#,
            r#"{"op":"hook_save","expected_revision":"r","hook":{"id":"x","command":["/bin/true"]}}"#,
            r#"{"op":"hook_test_match","hook":{"id":"x","command":["/bin/true"]},"path":"/notes/sample"}"#,
        ] {
            let mut s = UnixStream::connect(&sock).await.unwrap();
            s.write_all(payload.as_bytes()).await.unwrap();
            s.write_all(b"\n").await.unwrap();
            let mut resp = String::new();
            BufReader::new(s).read_line(&mut resp).await.unwrap();
            let val: serde_json::Value = serde_json::from_str(&resp).unwrap();
            assert_eq!(val["ok"], false, "expected rejection for {payload}: {val}");
            assert_eq!(
                val["error"], "invalid_request",
                "expected invalid_request for {payload}: {val}"
            );
        }

        // 7. Stopped host reports HostNotRunning.
        host.stop();
        assert!(matches!(
            host.hooks_status_json(),
            Err(MacHooksError::HostNotRunning { .. })
        ));
    }
}
