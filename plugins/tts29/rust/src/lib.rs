//! Compiled TTS29 playback plugin (`plugins/tts29/rust`).
//!
//! Speaks NIP-29 directly via Fava2 and projects spoken items using
//! `tts29-core` + `tts29-protocol` so Spiti+ plays TTS29 items natively on
//! Mac Catalyst and iPhone without requiring `TTS29.app` or a local synthesis
//! daemon.

pub mod client;
pub mod config;
pub mod provider;

use std::sync::Arc;

use spiti_plugin_api::{
    PathProvider, PluginCapabilities, PluginDescriptor, PluginError, SpitiRustPlugin,
};

use crate::client::Tts29Nip29Client;
use crate::config::{Tts29LocalConfig, parse_local_signer};
use crate::provider::Tts29PathProvider;

/// Root compiled Rust plugin for TTS29.
pub struct Tts29Plugin {
    provider: Arc<Tts29PathProvider>,
}

impl Default for Tts29Plugin {
    fn default() -> Self {
        Self::new()
    }
}

impl Tts29Plugin {
    pub fn new() -> Self {
        Self {
            provider: Arc::new(Tts29PathProvider::new(Arc::new(Tts29Nip29Client::new()))),
        }
    }

    pub fn with_client(client: Arc<Tts29Nip29Client>) -> Self {
        Self {
            provider: Arc::new(Tts29PathProvider::new(client)),
        }
    }
}

impl SpitiRustPlugin for Tts29Plugin {
    fn descriptor(&self) -> PluginDescriptor {
        PluginDescriptor {
            id: "tts29",
            display_name: "TTS29",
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
        let parsed: Tts29LocalConfig = if config_json.trim().is_empty() {
            Tts29LocalConfig::default()
        } else {
            serde_json::from_str(config_json).map_err(|e| {
                PluginError::InvalidConfig(format!("invalid TTS29 local config JSON: {e}"))
            })?
        };
        let normalized = parsed.normalized();
        if let Some(relay) = normalized.relay.as_deref() {
            fava_primitives::RelayUrl::parse(relay).map_err(|e| {
                PluginError::InvalidConfig(format!("invalid TTS29 relay URL `{relay}`: {e}"))
            })?;
        }
        if let Some(nsec) = normalized.nsec.as_deref() {
            parse_local_signer(nsec)?;
        }
        self.provider.update_local_config(normalized);
        Ok(())
    }

    fn query_plugin(&self, query_id: &str, params_json: &str) -> Result<Vec<u8>, PluginError> {
        self.provider.query_plugin(query_id, params_json)
    }
}
