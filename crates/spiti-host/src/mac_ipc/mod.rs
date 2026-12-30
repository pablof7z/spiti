//! In-process Mac Catalyst IPC bridges for UI commands and the embedded control socket host.
//!
//! All UniFFI-exported types remain unconditionally compiled across iOS and Mac Catalyst targets
//! so both targets generate identical Swift bindings.

mod bridge;
mod control_host;
mod ui_server;

#[cfg(all(
    test,
    any(target_os = "macos", target_os = "linux", target_abi = "macabi")
))]
mod tests;

pub use bridge::{
    DUPLICATE_COMMAND_OWNER_REASON, MacUiCommandBridge, MacUiCommandRequest, MacUiCommandResponse,
    MacUiRunParams, UiCommandBridgeSlot, dispatch_ui_run_command, list_ui_commands,
    merge_command_catalogs, merge_command_catalogs_json, new_ui_command_bridge_slot,
};
pub use control_host::{MacControlHostServer, MacHooksError};
pub use ui_server::MacHostServer;

/// Maximum encoded request size including the terminating newline.
pub const MAX_MAC_UI_REQUEST_BYTES: usize = 64 * 1024;
