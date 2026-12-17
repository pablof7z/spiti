//! Compiled Mosaico plugin (`plugins/mosaico/rust`).
//!
//! Speaks directly to Mosaico's local NDJSON Unix domain socket
//! (`~/.mosaico/daemon.sock`) with zero dependency on `crates/notes-peer`.

pub mod client;
pub mod provider;
pub mod signer;

use std::path::PathBuf;
use std::sync::Arc;

use spiti_plugin_api::{PathProvider, PluginCapabilities, PluginDescriptor, SpitiRustPlugin};

use crate::provider::MosaicoPathProvider;

/// Root compiled Rust plugin for Mosaico.
pub struct MosaicoPlugin {
    socket_override: Option<PathBuf>,
}

impl Default for MosaicoPlugin {
    fn default() -> Self {
        Self::new()
    }
}

impl MosaicoPlugin {
    pub fn new() -> Self {
        Self {
            socket_override: None,
        }
    }

    pub fn with_socket_path(socket_path: PathBuf) -> Self {
        Self {
            socket_override: Some(socket_path),
        }
    }
}

impl SpitiRustPlugin for MosaicoPlugin {
    fn descriptor(&self) -> PluginDescriptor {
        PluginDescriptor {
            id: "mosaico",
            display_name: "Mosaico",
            capabilities: PluginCapabilities {
                provides_paths: true,
                supports_write_back: true,
                provides_hooks: false,
            },
        }
    }

    fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
        Some(Arc::new(MosaicoPathProvider::new(
            self.socket_override.clone(),
        )))
    }
}
