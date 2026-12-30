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
pub(crate) mod note_observation;
pub mod router;

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, OnceLock};

use loro::{LoroDoc, LoroValue, ValueOrContainer};
pub use spiti_plugin_api;
use spiti_plugin_api::{
    CommandDescriptor, JsonObject, PathProvider, PluginDescriptor, PluginError,
    PluginHookSubscriber, PluginNoteActionContext, PluginNoteEntry, PluginNoteStore,
    PluginPropertyDescriptor, SpitiRustPlugin, canonical_plugin_command_id,
};

use crate::property_schema::normalize_property_key_str;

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
    owned_properties: Vec<(String, PluginPropertyDescriptor)>,
    property_owner_by_key: HashMap<String, &'static str>,
}

static COMPILED_REGISTRY: OnceLock<PluginRegistry> = OnceLock::new();

/// Single extracted plugin-owned property value for a note.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExtractedPluginProperty {
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub value: String,
}

impl PluginRegistry {
    pub fn from_compiled() -> Self {
        Self::new(generated_registry::compiled_rust_plugins())
    }

    pub fn compiled() -> &'static Self {
        COMPILED_REGISTRY.get_or_init(Self::from_compiled)
    }

    pub fn new(plugins: Vec<Arc<dyn SpitiRustPlugin>>) -> Self {
        let mut live_plugins = Vec::with_capacity(plugins.len());
        let mut descriptors = Vec::with_capacity(plugins.len());
        let mut by_id = HashMap::new();
        let mut descriptors_by_id = HashMap::new();
        let mut owned_properties = Vec::new();
        let mut property_owner_by_key = HashMap::new();
        for p in plugins {
            let Ok(desc) = call_plugin_infallible("<unknown>", "descriptor", || p.descriptor())
            else {
                continue;
            };
            if let Ok(prop_descs) =
                call_plugin_infallible(desc.id, "owned_property_descriptors", || {
                    p.owned_property_descriptors()
                })
            {
                for prop in prop_descs {
                    let key = normalize_property_key_str(prop.key);
                    if key.is_empty() || property_owner_by_key.contains_key(&key) {
                        continue;
                    }
                    property_owner_by_key.insert(key, desc.id);
                    owned_properties.push((desc.id.to_string(), prop));
                }
            }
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
            owned_properties,
            property_owner_by_key,
        }
    }

    pub fn uses_note_action_journal(&self, plugin_id: &str) -> bool {
        self.by_id.get(plugin_id).is_some_and(|plugin| {
            call_plugin_infallible(plugin_id, "uses_note_action_journal", || {
                plugin.uses_note_action_journal()
            })
            .unwrap_or(false)
        })
    }

    /// Returns all `(plugin_id, descriptor)` pairs for properties owned by compiled plugins.
    pub fn owned_property_descriptors(&self) -> &[(String, PluginPropertyDescriptor)] {
        &self.owned_properties
    }

    pub fn property_descriptor(
        &self,
        plugin_id: &str,
        key: &str,
    ) -> Option<&PluginPropertyDescriptor> {
        let canonical = normalize_property_key_str(key);
        self.owned_properties.iter().find_map(|(pid, descriptor)| {
            (pid == plugin_id && normalize_property_key_str(descriptor.key) == canonical)
                .then_some(descriptor)
        })
    }

    pub fn unavailable_note_properties(&self) -> Vec<String> {
        let mut keys: Vec<_> = self
            .owned_properties
            .iter()
            .filter(|(_, descriptor)| descriptor.live_only)
            .map(|(_, descriptor)| normalize_property_key_str(descriptor.key))
            .collect();
        keys.sort();
        keys
    }

    /// Returns the owning `plugin_id` if `raw_key` (after lowercase normalization) is owned by a plugin.
    pub fn property_owner(&self, raw_key: &str) -> Option<&'static str> {
        let canonical = normalize_property_key_str(raw_key);
        self.property_owner_by_key.get(&canonical).copied()
    }

    pub fn property_kind(&self, key: &str) -> Option<spiti_plugin_api::PluginPropertyKind> {
        self.owned_properties.iter().find_map(|(_, descriptor)| {
            (normalize_property_key_str(descriptor.key) == key).then_some(descriptor.kind)
        })
    }

    /// Extracts all declared plugin-owned properties from a note's `plugin/<note_uuid>` LoroDoc
    /// across all compiled plugins.
    pub fn extract_note_properties_from_doc(
        &self,
        plugin_doc: &LoroDoc,
    ) -> Vec<ExtractedPluginProperty> {
        let mut out = Vec::new();
        for (plugin, desc) in self.plugins.iter().zip(self.descriptors.iter()) {
            let declared: HashMap<String, &str> = self
                .owned_properties
                .iter()
                .filter(|(pid, _)| pid == desc.id)
                .map(|(_, prop)| (normalize_property_key_str(prop.key), prop.label))
                .collect();
            if declared.is_empty() {
                continue;
            }
            let map = plugin_doc.get_map(format!("plugin:{}", desc.id));
            let mut entries = Vec::new();
            map.for_each(|key, val| {
                if let ValueOrContainer::Value(LoroValue::String(s)) = val {
                    entries.push(PluginNoteEntry {
                        key: key.to_string(),
                        value_json: s.to_string(),
                    });
                }
            });
            if entries.is_empty() {
                continue;
            }
            entries.sort_by(|a, b| a.key.cmp(&b.key));
            let Ok(extracted) = call_plugin_infallible(desc.id, "extract_note_properties", || {
                plugin.extract_note_properties(&entries)
            }) else {
                continue;
            };
            for (raw_key, raw_val) in extracted {
                let key = normalize_property_key_str(&raw_key);
                let val = raw_val.trim().to_string();
                if val.is_empty() {
                    continue;
                }
                let Some(&label) = declared.get(&key) else {
                    continue;
                };
                out.push(ExtractedPluginProperty {
                    plugin_id: desc.id.to_string(),
                    key,
                    label: label.to_string(),
                    value: val,
                });
            }
        }
        out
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

    /// Notifies a compiled plugin of updated root plugin settings with panic containment.
    pub fn notify_plugin_settings_changed(
        &self,
        plugin_id: &str,
        revision: u64,
        settings: Option<&JsonObject>,
    ) {
        let Some(plugin) = self.get(plugin_id) else {
            return;
        };
        let _ = call_plugin(plugin_id, "on_plugin_settings_changed", || {
            plugin.on_plugin_settings_changed(revision, settings);
            Ok(())
        });
    }

    /// Applies a semantic settings mutation on a compiled plugin with panic containment.
    pub fn mutate_plugin_settings(
        &self,
        plugin_id: &str,
        mutation_id: &str,
        params_json: &str,
        current: Option<&JsonObject>,
    ) -> Result<Option<JsonObject>, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        call_plugin(plugin_id, "mutate_plugin_settings", || {
            plugin.mutate_plugin_settings(mutation_id, params_json, current)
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

    /// Opens a compiled plugin's live revision stream with full panic containment.
    pub fn open_stream(
        &self,
        plugin_id: &str,
        stream_id: &str,
        params_json: &str,
    ) -> Result<Box<dyn spiti_plugin_api::PluginRevisionStream>, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        let canonical_id = plugin.descriptor().id;
        let stream = call_plugin(canonical_id, "open_stream", || {
            plugin.open_stream(stream_id, params_json)
        })?;
        Ok(Box::new(guard::GuardedPluginRevisionStream::new(
            canonical_id,
            stream,
        )))
    }

    /// Executes a mount-independent write action against a compiled plugin with panic containment.
    pub fn invoke_plugin_action(
        &self,
        plugin_id: &str,
        action_id: &str,
        params_json: &str,
    ) -> Result<spiti_plugin_api::ProviderActionResult, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        call_plugin(plugin_id, "invoke_plugin_action", || {
            plugin.invoke_plugin_action(action_id, params_json)
        })
    }

    /// Applies a mount editor draft to current mount options with panic containment.
    pub fn patch_mount_options(
        &self,
        plugin_id: &str,
        original: &JsonObject,
        current: &JsonObject,
        edits_json: &str,
    ) -> Result<JsonObject, PluginError> {
        let plugin = self
            .get(plugin_id)
            .ok_or_else(|| PluginError::NotFound(plugin_id.to_string()))?;
        call_plugin(plugin_id, "patch_mount_options", || {
            plugin.patch_mount_options(original, current, edits_json)
        })
    }

    /// Runs a note-scoped plugin action with capability check and panic containment.
    pub fn invoke_note_action(
        &self,
        plugin_id: &str,
        ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload: &serde_json::Value,
    ) -> Result<serde_json::Value, PluginError> {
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
            plugin.invoke_note_action(ctx, store, action_id, payload)
        })
    }

    /// Returns validated canonical command descriptors for all compiled Rust plugins.
    pub fn owns_headless_command(&self, command_id: &str) -> bool {
        self.command_descriptors().ok().is_some_and(|commands| {
            commands.into_iter().any(|command| {
                command.id == command_id
                    && command.execution_mode == spiti_plugin_api::CommandExecutionMode::Headless
            })
        })
    }

    pub fn headless_command<'a>(&self, id: &'a str) -> Option<(&'a str, &'a str)> {
        let parts = spiti_plugin_api::parse_canonical_plugin_command_id(id)?;
        self.owns_headless_command(id).then_some(parts)
    }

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
                    output_fields: action.output_fields,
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
                output_fields: Vec::new(),
            }]
        }
    }

    #[cfg(feature = "bundled-plugins")]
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
