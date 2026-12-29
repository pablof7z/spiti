use std::sync::Arc;

use uuid::Uuid;

use crate::daemon::GroupManager;

use super::{
    dispatch::group_resolve_error_response,
    protocol::{ControlRequest, ControlResponse},
};

pub(super) async fn handle_admin(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
        ControlRequest::Health { group } => {
            if let Some(selector) = group.as_deref() {
                match manager.resolve(Some(selector)).await {
                    Ok(entry) => ControlResponse::Ok {
                        ok: true,
                        body: serde_json::json!({
                            "group_id": entry.group_id.to_string(),
                            "endpoint_id": entry.peer.endpoint_id(),
                        }),
                    },
                    Err(err) => group_resolve_error_response(err),
                }
            } else {
                let groups = manager.list_groups().await;
                let single = (groups.len() == 1).then(|| &groups[0]);
                let qos = crate::daemon::macos_thread_qos_class();
                ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group_count": groups.len(),
                        "group_id": single.map(|g| g.id.clone()),
                        "endpoint_id": single.map(|g| g.endpoint_id.clone()),
                        "groups": groups,
                        "qos_class": qos,
                        "throttled": qos.is_some_and(crate::daemon::is_throttled_macos_qos),
                    }),
                }
            }
        }
        ControlRequest::ListGroups => {
            let groups = manager.list_groups().await;
            ControlResponse::Ok {
                ok: true,
                body: serde_json::json!({ "groups": groups }),
            }
        }
        ControlRequest::ListCommands => {
            match notes_peer::plugins::PluginRegistry::from_compiled().command_descriptors() {
                Ok(commands) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "commands": commands }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "command_registry_invalid".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::ReloadGroup { group_id } => {
            if manager.is_embedded() {
                return ControlResponse::Error {
                    ok: false,
                    error: "unsupported".into(),
                    message: "group membership is managed by Spiti+.app on macOS".into(),
                };
            }
            match Uuid::parse_str(group_id.trim()) {
                Ok(id) => match manager.load_group(id).await {
                    Ok(summary) => ControlResponse::Ok {
                        ok: true,
                        body: serde_json::json!({ "group": summary }),
                    },
                    Err(err) => ControlResponse::Error {
                        ok: false,
                        error: "reload_failed".into(),
                        message: err.to_string(),
                    },
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: format!("invalid group_id: {err}"),
                },
            }
        }
        ControlRequest::RemoveGroup { group_id } => {
            if manager.is_embedded() {
                return ControlResponse::Error {
                    ok: false,
                    error: "unsupported".into(),
                    message: "group membership is managed by Spiti+.app on macOS".into(),
                };
            }
            match Uuid::parse_str(group_id.trim()) {
                Ok(id) => match manager.unload_group(id).await {
                    Ok(removed) => ControlResponse::Ok {
                        ok: true,
                        body: serde_json::json!({ "removed": removed }),
                    },
                    Err(err) => ControlResponse::Error {
                        ok: false,
                        error: "remove_failed".into(),
                        message: err.to_string(),
                    },
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: format!("invalid group_id: {err}"),
                },
            }
        }
        ControlRequest::VerifyPeer { endpoint_id, group } => {
            let outcome = if let Some(sel) = group.as_deref() {
                let entry = match manager.resolve(Some(sel)).await {
                    Ok(entry) => entry,
                    Err(err) => return group_resolve_error_response(err),
                };
                entry.workspace.verify_enrolled_peer(&endpoint_id)
            } else {
                manager.verify_peer_any_group(&endpoint_id).await
            };
            match outcome {
                Ok(Some((group_id, member_id, member_name))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "authorized": true,
                        "group_id": group_id,
                        "member_id": member_id,
                        "member_name": member_name,
                    }),
                },
                Ok(None) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "authorized": false }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "verify_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        _ => unreachable!("routed only admin requests"),
    }
}
