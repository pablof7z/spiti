use std::sync::Arc;

use crate::daemon::{GroupManager, GroupResolveError};

use super::{
    handlers_admin::handle_admin,
    handlers_edits::handle_edits,
    handlers_notes::handle_notes,
    handlers_runtime::handle_runtime,
    protocol::{ControlRequest, ControlResponse},
};

pub(super) fn group_resolve_error_response(err: GroupResolveError) -> ControlResponse {
    ControlResponse::Error {
        ok: false,
        error: err.wire_code().into(),
        message: err.to_string(),
    }
}

pub(super) async fn dispatch(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
        ControlRequest::Health { .. }
        | ControlRequest::ListGroups
        | ControlRequest::ListCommands
        | ControlRequest::ReloadGroup { .. }
        | ControlRequest::RemoveGroup { .. }
        | ControlRequest::VerifyPeer { .. } => handle_admin(request, manager).await,
        ControlRequest::SearchEvaluate { .. }
        | ControlRequest::List { .. }
        | ControlRequest::Read { .. }
        | ControlRequest::Attachments { .. }
        | ControlRequest::Doctor { .. } => handle_notes(request, manager).await,
        ControlRequest::Edit { .. }
        | ControlRequest::Attach { .. }
        | ControlRequest::Move { .. } => handle_edits(request, manager).await,
        ControlRequest::RunCommand { .. }
        | ControlRequest::UiCommand { .. }
        | ControlRequest::PresenceSet { .. }
        | ControlRequest::PresenceClear { .. }
        | ControlRequest::PresenceList { .. } => handle_runtime(request, manager).await,
        ControlRequest::Watch { .. } => unreachable!("Watch is handled in handle_connection"),
    }
}
