use std::sync::Arc;

use crate::daemon::GroupManager;

use super::{
    handlers_admin::handle_admin,
    handlers_edits::handle_edits,
    handlers_notes::handle_notes,
    handlers_runtime::handle_runtime,
    protocol::{ControlRequest, ControlResponse},
};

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
        ControlRequest::SearchSnapshot { .. }
        | ControlRequest::List { .. }
        | ControlRequest::Read { .. }
        | ControlRequest::Attachments { .. }
        | ControlRequest::Doctor { .. } => handle_notes(request, manager).await,
        ControlRequest::Guarded { .. }
        | ControlRequest::TreeEdit { .. }
        | ControlRequest::Attach { .. }
        | ControlRequest::Move { .. } => handle_edits(request, manager).await,
        ControlRequest::PluginAction { .. }
        | ControlRequest::PresenceSet { .. }
        | ControlRequest::PresenceClear { .. }
        | ControlRequest::PresenceList { .. } => handle_runtime(request, manager).await,
        ControlRequest::Watch { .. } => unreachable!("Watch is handled in handle_connection"),
    }
}
