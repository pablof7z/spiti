use std::sync::Arc;

use base64::{Engine, engine::general_purpose::STANDARD};

use crate::{daemon::GroupManager, force::ForceFlags, tree_edit};

use super::{
    dispatch::group_resolve_error_response,
    protocol::{ControlRequest, ControlResponse},
};

pub(super) async fn handle_edits(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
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
                Err(err) => return group_resolve_error_response(err),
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
                Err(err) => return group_resolve_error_response(err),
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
                Err(err) => return group_resolve_error_response(err),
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
