use std::sync::Arc;

use base64::{Engine, engine::general_purpose::STANDARD};

use crate::{daemon::GroupManager, force::ForceFlags, guarded_edit, tree_edit};

use super::protocol::{ControlRequest, ControlResponse};

pub(super) async fn handle_edits(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
        ControlRequest::Guarded { group_id, request } => {
            let group_id_str = group_id.to_string();
            let entry = match manager.resolve(Some(&group_id_str)).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_mismatch".into(),
                        message: err.to_string(),
                    };
                }
            };
            let group_label = manager.group_label(&entry).await;
            match guarded_edit::execute(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &group_label,
                request,
            )
            .await
            {
                Ok(body) => ControlResponse::Ok { ok: true, body },
                Err(error) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: error.to_string(),
                },
            }
        }
        ControlRequest::TreeEdit {
            group,
            patches,
            dry_run,
            force,
            session,
            baseline_session_id,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            let force_flags = ForceFlags::from_slice(&force);
            match tree_edit::apply_tree_edit(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                patches,
                dry_run,
                &force_flags,
                session.as_ref(),
                baseline_session_id.as_deref(),
            )
            .await
            {
                Ok(response) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::to_value(response).unwrap_or_default(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Attach {
            group,
            path,
            image_base64,
            alt,
            session,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            let bytes = match STANDARD.decode(image_base64) {
                Ok(bytes) => bytes,
                Err(_) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "invalid_request".into(),
                        message: "invalid photo encoding".into(),
                    };
                }
            };
            match tree_edit::attach_photo(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                path,
                bytes,
                &alt,
                session.as_ref(),
            )
            .await
            {
                Ok(response) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::to_value(response).unwrap_or_default(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Move {
            group,
            from,
            to,
            dry_run,
            force,
            session,
            baseline_session_id,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            let force_flags = ForceFlags::from_slice(&force);
            match tree_edit::apply_move(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &from,
                &to,
                dry_run,
                &force_flags,
                session.as_ref(),
                baseline_session_id.as_deref(),
            )
            .await
            {
                Ok(response) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::to_value(response).unwrap_or_default(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: err.to_string(),
                },
            }
        }
        _ => unreachable!("routed only edit requests"),
    }
}
