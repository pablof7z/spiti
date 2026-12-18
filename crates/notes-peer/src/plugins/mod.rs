//! Host plugin subsystem inside `crates/notes-peer`.
//!
//! Owns:
//! - `config.rs`: sole parser/writer/validator of `plugins.enabled` & `plugins.mounts`
//!   inside synced `.settings.json` (`SettingsCatalog`).
//! - `router.rs`: `NamespaceRouter` resolving `LogicalPath` across Loro (`PathResolver`)
//!   and compiled `PathProvider`s with mount-containment enforcement.
//! - `generated_registry.rs`: compile-time list of compiled `SpitiRustPlugin`s from `plugins.yaml`.

pub mod config;
pub mod ffi;
pub mod generated_registry;
pub mod note_data;
pub mod router;

use std::collections::HashMap;
use std::sync::Arc;

use spiti_plugin_api::{PathProvider, PluginDescriptor, PluginHookSubscriber, SpitiRustPlugin};

/// Registry of all compiled-in Rust plugins for the current target.
#[derive(Clone, Default)]
pub struct PluginRegistry {
    plugins: Vec<Arc<dyn SpitiRustPlugin>>,
    by_id: HashMap<&'static str, Arc<dyn SpitiRustPlugin>>,
}

impl PluginRegistry {
    pub fn from_compiled() -> Self {
        Self::new(generated_registry::compiled_rust_plugins())
    }

    pub fn new(plugins: Vec<Arc<dyn SpitiRustPlugin>>) -> Self {
        let mut by_id = HashMap::new();
        for p in &plugins {
            by_id.insert(p.descriptor().id, Arc::clone(p));
        }
        Self { plugins, by_id }
    }

    pub fn descriptors(&self) -> Vec<PluginDescriptor> {
        self.plugins.iter().map(|p| p.descriptor()).collect()
    }

    pub fn get(&self, plugin_id: &str) -> Option<Arc<dyn SpitiRustPlugin>> {
        self.by_id.get(plugin_id).cloned()
    }

    pub fn path_provider(&self, plugin_id: &str) -> Option<Arc<dyn PathProvider>> {
        self.by_id.get(plugin_id).and_then(|p| p.path_provider())
    }

    pub fn hook_subscribers(&self) -> Vec<(String, Arc<dyn PluginHookSubscriber>)> {
        self.plugins
            .iter()
            .filter_map(|p| {
                let id = p.descriptor().id.to_string();
                p.hook_subscriber().map(|sub| (id, sub))
            })
            .collect()
    }
}
