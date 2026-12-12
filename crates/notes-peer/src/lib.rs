pub mod checkpoint;
mod ffi;
pub mod folder;
pub mod group;
mod group_mobile;
pub mod history;
pub mod markdown;
pub use ffi::{
    LocalNotes, PeerInviteInfo, PeerNoteChange, PeerNoteWrite, WorkspaceError, inspect_invite,
};
mod presence;
pub mod session;
pub mod transport;
uniffi::setup_scaffolding!();
pub mod workspace;
pub mod workspace_path;
