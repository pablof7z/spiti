mod dispatch;
mod handlers_admin;
mod handlers_edits;
mod handlers_notes;
mod handlers_runtime;
mod protocol;
mod server;

#[cfg(all(unix, test))]
mod tests;

pub use crate::workspace_peer::NoteListItem;
pub use protocol::{ControlRequest, ControlResponse};
pub use server::ControlSocketServer;
