uniffi::setup_scaffolding!();

pub mod cli_path;
pub mod cli_session;
pub mod config;
pub mod control_socket;
pub mod daemon;
pub mod force;
mod frontmatter;
pub mod guarded_edit;
pub mod hooks;
pub use notes_peer::link_rewrite;
pub mod mac_ipc;
pub mod node_launch;
pub mod outline;
pub mod tree_edit;
pub mod watch;
pub mod workspace_peer;
pub mod write_tx;
