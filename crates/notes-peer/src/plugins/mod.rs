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
pub mod guard;
pub mod note_data;
pub mod router;

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

pub use spiti_plugin_api;
use spiti_plugin_api::{
    CommandDescriptor, PathProvider, PluginDescriptor, PluginError, PluginHookSubscriber,
    PluginNoteActionContext, PluginNoteActionResult, PluginNoteStore, SpitiRustPlugin,
    canonical_plugin_command_id,
};

use self::guard::{
    GuardedHookSubscriber, GuardedPathProvider, call_plugin, call_plugin_infallible,
};

/// Registry of all compiled-in Rust plugins for the current target.
#[derive(Clone, Default)]
pub struct PluginRegistry {
    plugins: Vec<Arc<dyn SpitiRustPlugin>>,
    descriptors: Vec<PluginDescriptor>,
    by_id: HashMap<&'static str, Arc<dyn SpitiRustPlugin>>,
    descriptors_by_id: HashMap<&'static str, PluginDescriptor>,
}

impl PluginRegistry {
    pub fn from_compiled() -> Self {
        Self::new(generated_registry::compiled_rust_plugins())
    }

    pub fn new(plugins: Vec<Arc<dyn SpitiRustPlugin>>) -> Self {
        let mut live_plugins = Vec::with_capacity(plugins.len());
        let mut descriptors = Vec::with_capacity(plugins.len());
        let mut by_id = HashMap::new();
        let mut descriptors_by_id = HashMap::new();
        for p in plugins {
            let Ok(desc) = call_plugin_infallible("<unknown>", "descriptor", || p.descriptor())
            else {
                continue;
            };
            by_id.insert(desc.id, Arc::clone(&p));
            descriptors_by_id.insert(desc.id, desc.clone());
            live_plugins.push(p);
            descriptors.push(desc);
        }
        Self {
            plugins: live_plugins,
            descriptors,
            by_id,
            descriptors_by_id,
        }
    }

    pub fn descriptors(&self) -> Vec<PluginDescriptor> {
        self.descriptors.clone()
    }

    pub fn descriptor(&self, plugin_id: &str) -> Option<&PluginDescriptor> {
        self.descriptors_by_id.get(plugin_id)
    }

    pub fn get(&self, plugin_id: &str) -> Option<Arc<dyn SpitiRustPlugin>> {
        self.by_id.get(plugin_id).cloned()
    }

    pub fn path_provider(&self, plugin_id: &str) -> Option<Arc<dyn PathProvider>> {
        let plugin = self.by_id.get(plugin_id)?;
        let desc = self.descriptors_by_id.get(plugin_id)?;
        let provider = call_plugin_infallible(desc.id, "path_provider", || plugin.path_provider())
            .ok()
            .flatten()?;
        Some(Arc::new(GuardedPathProvider::new(desc.id, provider)))
    }

    pub fn hook_subscribers(&self) -> Vec<(String, Arc<dyn PluginHookSubscriber>)> {
        self.plugins
            .iter()
            .zip(self.descriptors.iter())
            .filter_map(|(p, desc)| {
                let sub =
                    call_plugin_infallible(desc.id, "hook_subscriber", || p.hook_subscriber())
                        .ok()
                        .flatten()?;
                let guarded: Arc<dyn PluginHookSubscriber> =
                    Arc::new(GuardedHookSubscriber::new(desc.id, sub));
                Some((desc.id.to_string(), guarded))
            })
            .collect()
    }

    /// Applies device-local configuration to a compiled plugin with panic containment.
    pub fn update_local_config(
        &self,
        plugin_id: &str,
        config_json: &str,
    ) -> Result<(), PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        call_plugin(plugin_id, "update_local_config", || {
            plugin.update_local_config(config_json)
        })
    }

    /// Runs a mount-independent read-only query against a compiled plugin with panic containment.
    pub fn query_plugin(
        &self,
        plugin_id: &str,
        query_id: &str,
        params_json: &str,
    ) -> Result<Vec<u8>, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        call_plugin(plugin_id, "query_plugin", || {
            plugin.query_plugin(query_id, params_json)
        })
    }

    /// Runs a note-scoped plugin action with capability check and panic containment.
    pub fn invoke_note_action(
        &self,
        plugin_id: &str,
        ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload_json: &str,
    ) -> Result<PluginNoteActionResult, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        let desc = self
            .descriptor(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        if !desc.capabilities.provides_note_actions {
            return Err(PluginError::CapabilityDenied(format!(
                "Plugin `{plugin_id}` does not support note actions"
            )));
        }
        call_plugin(plugin_id, "invoke_note_action", || {
            plugin.invoke_note_action(ctx, store, action_id, payload_json)
        })
    }

    /// Returns validated canonical command descriptors for all compiled Rust plugins.
    pub fn command_descriptors(&self) -> Result<Vec<CommandDescriptor>, PluginError> {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for (plugin, desc) in self.plugins.iter().zip(self.descriptors.iter()) {
            let actions = call_plugin_infallible(desc.id, "note_action_descriptors", || {
                plugin.note_action_descriptors()
            })?;
            for action in actions {
                let canonical = canonical_plugin_command_id(desc.id, &action.action_id)?;
                if !seen.insert(canonical.clone()) {
                    return Err(PluginError::InvalidAction(format!(
                        "duplicate canonical plugin command ID '{canonical}'"
                    )));
                }
                out.push(CommandDescriptor {
                    id: canonical,
                    title: action.title,
                    description: action.description,
                    scope: action.scope,
                    execution_mode: action.execution_mode,
                    input_schema: action.input_schema,
                    produces_output: action.produces_output,
                    available: true,
                    unavailable_reason: None,
                    source: Some("daemon".to_string()),
                });
            }
        }
        out.sort_by(|a, b| a.id.cmp(&b.id));
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use spiti_plugin_api::{
        CommandExecutionMode, CommandScope, PluginActionDescriptor, PluginCapabilities,
    };

    struct BadActionPlugin;

    impl SpitiRustPlugin for BadActionPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "fixture",
                display_name: "Fixture",
                capabilities: PluginCapabilities::default(),
            }
        }

        fn note_action_descriptors(&self) -> Vec<PluginActionDescriptor> {
            vec![PluginActionDescriptor {
                action_id: "fixture.already-qualified".to_string(),
                title: "Bad".to_string(),
                description: "Should be rejected".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({}),
                produces_output: false,
            }]
        }
    }

    #[test]
    fn compiled_plugins_publish_valid_unique_command_descriptors() {
        let registry = PluginRegistry::from_compiled();
        let commands = registry
            .command_descriptors()
            .expect("compiled plugins must have valid unique command descriptors");
        assert!(
            commands.iter().any(|c| c.id == "plugin.pad.list"),
            "expected plugin.pad.list in {commands:?}"
        );
        assert!(
            commands.iter().any(|c| c.id == "plugin.pad.reply"),
            "expected plugin.pad.reply in {commands:?}"
        );
    }

    #[test]
    fn rejects_already_qualified_local_action_id() {
        let registry = PluginRegistry::new(vec![Arc::new(BadActionPlugin)]);
        let err = registry
            .command_descriptors()
            .expect_err("qualified local action ID must fail validation");
        assert!(err.to_string().contains("fixture.already-qualified"));
    }
}
