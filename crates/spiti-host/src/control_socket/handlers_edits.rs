use std::sync::Arc;

use base64::{Engine, engine::general_purpose::STANDARD};

use crate::{daemon::GroupManager, note_edit};

use super::{
    dispatch::group_resolve_error_response,
    protocol::{ControlRequest, ControlResponse},
};

pub(super) async fn handle_edits(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
        ControlRequest::Edit {
            group,
            patches,
            session,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            match note_edit::apply_edits(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                patches.into_entries(),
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
            match note_edit::attach_file(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &path,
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
            session,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => return group_resolve_error_response(err),
            };
            match note_edit::apply_move(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &from,
                &to,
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
        _ => unreachable!("routed only edit requests"),
    }
}
