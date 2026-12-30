use std::sync::Arc;

use anyhow::Result;
use notes_peer::plugins::PluginRegistry;

use crate::{
    cli_path::{display_storage_path, missing_note_error, resolve_existing_with_hint},
    daemon::GroupManager,
};

use super::{
    dispatch::group_resolve_error_response,
    protocol::{ControlRequest, ControlResponse},
};

pub(super) async fn handle_runtime(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
        ControlRequest::RunCommand {
            group,
            id,
            path,
            allow_prompt,
            payload,
            author,
            role,
        } => {
            if !PluginRegistry::from_compiled().owns_headless_command(&id) {
                return ControlResponse::Error {
                    ok: false,
                    error: "owner_unavailable".into(),
                    message: format!("This daemon does not own '{id}'."),
                };
            }
            let Some(path) = path.filter(|path| !path.trim().is_empty()) else {
                let message = if allow_prompt {
                    "Missing required command input: path (--path). No presenter is available."
                } else {
                    "Missing required command input: path (--path)."
                };
                return ControlResponse::Error {
                    ok: false,
                    error: "missing_input".into(),
                    message: message.into(),
                };
            };
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<serde_json::Value> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                let res = peer
                    .invoke_headless_command(&canonical_logical, &id, payload, author, role, None)
                    .map_err(|err| anyhow::anyhow!("{err}"))?;
                Ok(serde_json::json!({
                    "path": canonical_logical,
                    "result": res.payload,
                }))
            })
            .await
            {
                Ok(Ok(body)) => ControlResponse::Ok { ok: true, body },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "plugin_action_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "internal_error".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::UiCommand { command, params } => {
            let Some(bridge) = manager.ui_command_bridge() else {
                return ControlResponse::Error {
                    ok: false,
                    error: "ui_unavailable".into(),
                    message: "Spiti+ UI is not attached to this control socket.".into(),
                };
            };
            let request = crate::mac_ipc::MacUiCommandRequest { command, params };
            let request_json = match serde_json::to_string(&request) {
                Ok(json) => json,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "invalid_request".into(),
                        message: format!("serialize UI command request: {err}"),
                    };
                }
            };
            let response_json = bridge.handle_command_json(request_json).await;
            let response = match serde_json::from_str::<crate::mac_ipc::MacUiCommandResponse>(
                &response_json,
            ) {
                Ok(resp) => resp,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "ui_command_failed".into(),
                        message: format!("invalid UI command response JSON: {err}"),
                    };
                }
            };
            if response.ok {
                let mut body = serde_json::Map::new();
                if let Some(result) = response.result {
                    body.insert("result".into(), result);
                }
                if let Some(commands) = response.commands {
                    match serde_json::to_value(commands) {
                        Ok(val) => {
                            body.insert("commands".into(), val);
                        }
                        Err(err) => {
                            return ControlResponse::Error {
                                ok: false,
                                error: "internal_error".into(),
                                message: format!("serialize UI command catalog: {err}"),
                            };
                        }
                    }
                }
                ControlResponse::Ok {
                    ok: true,
                    body: serde_json::Value::Object(body),
                }
            } else {
                ControlResponse::Error {
                    ok: false,
                    error: if response.unavailable {
                        "ui_command_unavailable".into()
                    } else {
                        "ui_command_failed".into()
                    },
                    message: response
                        .error
                        .unwrap_or_else(|| "The Mac app rejected the UI command.".into()),
                }
            }
        }
        ControlRequest::PresenceSet {
            group,
            path,
            system,
            id,
            name,
            activity,
            ttl_secs,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<(String, String)> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                peer.publish_external_presence(
                    storage.as_str().to_owned(),
                    system,
                    id,
                    name,
                    activity,
                    ttl_secs.clamp(1, 300),
                )
                .map_err(|err| anyhow::anyhow!("publish presence failed: {err}"))?;
                Ok((canonical_logical, storage.as_str().to_owned()))
            })
            .await
            {
                Ok(Ok((logical, _))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "path": logical,
                        "ttl_secs": ttl_secs.clamp(1, 300),
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::PresenceClear {
            group,
            path,
            system,
            id,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<(String, bool)> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, _hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    return Ok((logical.as_str().to_owned(), false));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                let cleared = peer
                    .clear_external_presence(storage.as_str().to_owned(), system, id)
                    .map_err(|err| anyhow::anyhow!("clear presence failed: {err}"))?;
                Ok((canonical_logical, cleared))
            })
            .await
            {
                Ok(Ok((logical, cleared))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "path": logical,
                        "cleared": cleared,
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::PresenceList { group } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            let group_label = manager.group_label(&entry).await;
            match tokio::task::spawn_blocking(move || -> Result<Vec<serde_json::Value>> {
                let resolver = workspace.load_path_resolver()?;
                let items = peer
                    .group_presence()
                    .map_err(|err| anyhow::anyhow!("read presence failed: {err}"))?;
                Ok(items
                    .into_iter()
                    .map(|item| {
                        let logical = display_storage_path(&item.path, &resolver);
                        serde_json::json!({
                            "path": logical,
                            "active": item.active.into_iter().map(|p| serde_json::json!({
                                "endpoint": p.endpoint,
                                "presentity": p.presentity,
                                "name": p.name,
                                "editing": p.editing,
                                "activity": p.activity,
                            })).collect::<Vec<_>>(),
                            "last_seen_ms": item.last_seen_ms,
                            "last_endpoint": item.last_endpoint,
                            "last_presentity": item.last_presentity,
                            "last_name": item.last_name,
                        })
                    })
                    .collect())
            })
            .await
            {
                Ok(Ok(entries)) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group": group_label,
                        "presence": entries,
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        _ => unreachable!("routed only runtime requests"),
    }
}

pub(super) async fn dispatch_watch(
    group: Option<String>,
    path: String,
    ignore_agent_edits: bool,
    timeout_secs: Option<u64>,
    manager: &Arc<GroupManager>,
    cancel_rx: tokio::sync::watch::Receiver<bool>,
) -> ControlResponse {
    let entry = match manager.resolve(group.as_deref()).await {
        Ok(entry) => entry,
        Err(err) => return group_resolve_error_response(err),
    };
    let group_name = entry.name.read().await.clone();
    let timeout = timeout_secs.map(std::time::Duration::from_secs);
    match crate::watch::watch_path(
        &entry,
        group_name,
        &path,
        ignore_agent_edits,
        timeout,
        cancel_rx,
    )
    .await
    {
        Ok(outcome) => ControlResponse::Ok {
            ok: true,
            body: serde_json::to_value(outcome).unwrap_or_default(),
        },
        Err(err) => ControlResponse::Error {
            ok: false,
            error: "watch_failed".into(),
            message: err.to_string(),
        },
    }
}
