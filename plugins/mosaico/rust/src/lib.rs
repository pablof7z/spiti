//! Compiled Mosaico plugin (`plugins/mosaico/rust`).
//!
//! Speaks NIP-29 directly to the configured Mosaico relay using Fava2 so it
//! works identically on iPhone, iPad, Mac Catalyst, and daemon without
//! requiring a local Mosaico daemon on the device.

pub mod client;
pub mod provider;
pub mod signer;

use std::sync::Arc;

use spiti_plugin_api::{
    PathProvider, PluginCapabilities, PluginDescriptor, PluginError, SpitiRustPlugin,
};

use crate::client::MosaicoNip29Client;
use crate::provider::MosaicoPathProvider;
use crate::signer::MosaicoLocalConfig;

/// Root compiled Rust plugin for Mosaico.
pub struct MosaicoPlugin {
    provider: Arc<MosaicoPathProvider>,
}

impl Default for MosaicoPlugin {
    fn default() -> Self {
        Self::new()
    }
}

impl MosaicoPlugin {
    pub fn new() -> Self {
        Self {
            provider: Arc::new(MosaicoPathProvider::new(
                Arc::new(MosaicoNip29Client::new()),
            )),
        }
    }

    pub fn with_client(client: Arc<MosaicoNip29Client>) -> Self {
        Self {
            provider: Arc::new(MosaicoPathProvider::new(client)),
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
                provides_note_actions: false,
            },
        }
    }

    fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
        Some(Arc::clone(&self.provider) as Arc<dyn PathProvider>)
    }

    fn update_local_config(&self, config_json: &str) -> Result<(), PluginError> {
        let parsed: MosaicoLocalConfig = if config_json.trim().is_empty() {
            MosaicoLocalConfig::default()
        } else {
            serde_json::from_str(config_json).map_err(|e| {
                PluginError::InvalidConfig(format!("invalid Mosaico local config JSON: {e}"))
            })?
        };
        let normalized = parsed.normalized();
        if let Some(relay) = normalized.relay.as_deref() {
            fava_primitives::RelayUrl::parse(relay).map_err(|e| {
                PluginError::InvalidConfig(format!("Invalid Mosaico relay URL `{relay}`: {e}"))
            })?;
        }
        if let Some(nsec) = normalized.nsec.as_deref() {
            crate::signer::parse_local_signer(nsec)?;
        }
        self.provider.update_local_config(normalized);
        Ok(())
    }

    fn query_plugin(&self, query_id: &str, params_json: &str) -> Result<Vec<u8>, PluginError> {
        match query_id {
            "catalog" => {
                let relay_override = if params_json.trim().is_empty() {
                    None
                } else {
                    let parsed: serde_json::Value =
                        serde_json::from_str(params_json).map_err(|e| {
                            PluginError::InvalidAction(format!("invalid catalog params JSON: {e}"))
                        })?;
                    parsed
                        .get("relay")
                        .and_then(serde_json::Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(ToString::to_string)
                };
                let catalog = self.provider.load_catalog(relay_override.as_deref())?;
                serde_json::to_vec(&catalog)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico query: {other}"
            ))),
        }
    }
}
