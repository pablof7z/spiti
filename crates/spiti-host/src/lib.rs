uniffi::setup_scaffolding!();

pub(crate) mod change_attribution;
pub mod cli_path;
pub mod cli_session;
pub mod config;
pub mod control_socket;
pub mod daemon;
pub mod doctor;
pub mod force;

pub mod guarded_edit;
pub mod hook_store;
pub mod hooks;
pub use notes_peer::link_rewrite;
pub mod local_workspaces;
pub mod mac_ipc;
pub mod node_launch;
pub mod open_resolver;
pub mod outline;
pub(crate) mod plugin_prop_delta;
pub mod search_engine;
pub mod tree_edit;
pub mod watch;
pub mod workspace_peer;
pub mod write_tx;
