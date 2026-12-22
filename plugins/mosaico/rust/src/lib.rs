//! Compiled Mosaico plugin (`plugins/mosaico/rust`).
//!
//! Speaks NIP-29 directly to the configured Mosaico relay using Fava2 so it
//! works identically on iPhone, iPad, Mac Catalyst, and daemon without
//! requiring a local Mosaico daemon on the device.

pub mod client;
mod mount_filters;
pub mod provider;
pub mod signer;

use std::sync::Arc;
use std::time::Duration;

use spiti_plugin_api::{
    CommandExecutionMode, CommandScope, PATCH_MOUNT_OPTIONS_QUERY, PathProvider,
    PluginActionDescriptor, PluginCapabilities, PluginDescriptor, PluginError,
    PluginNoteActionContext, PluginNoteActionResult, PluginNoteEntry, PluginNoteStore,
    PluginPropertyDescriptor, PluginPropertyKind, SpitiRustPlugin,
};

/// Canonical plugin-owned property keys for Mosaico.
pub const MOSAICO_ENABLED_PROP: &str = "mosaico";
pub const MOSAICO_AGENT_PROP: &str = "mosaico-agent";

/// Internal sidecar entry keys stored under `plugin:mosaico` in `plugin/<note_uuid>`.
pub const MOSAICO_ENABLED_ENTRY_KEY: &str = "enabled";
pub const MOSAICO_AGENT_ENTRY_KEY: &str = "agent";

fn normalize_agent_handle(raw: &str) -> Result<Option<String>, PluginError> {
    let mut trimmed = raw.trim();
    while let Some(rest) = trimmed.strip_prefix('@') {
        trimmed = rest;
    }
    let normalized = trimmed.trim().to_ascii_lowercase();
    if normalized.is_empty() {
        return Ok(None);
    }
    let bytes = normalized.as_bytes();
    let valid_len = (2..=64).contains(&bytes.len());
    let valid_start = bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit();
    let valid_rest = bytes[1..]
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_' || *b == b'-');
    if !(valid_len && valid_start && valid_rest) {
        return Err(PluginError::InvalidAction(format!(
            "invalid Mosaico agent handle `{raw}` (expected [a-z0-9][a-z0-9_-]{{1,63}})"
        )));
    }
    Ok(Some(normalized))
}

fn parse_enabled_value(value: &serde_json::Value) -> Result<bool, PluginError> {
    match value {
        serde_json::Value::Null => Ok(false),
        serde_json::Value::Bool(b) => Ok(*b),
        serde_json::Value::String(s) => match s.trim().to_ascii_lowercase().as_str() {
            "" | "false" | "0" | "no" => Ok(false),
            "true" | "1" | "yes" => Ok(true),
            other => Err(PluginError::InvalidAction(format!(
                "invalid boolean value `{other}` for `{MOSAICO_ENABLED_PROP}`"
            ))),
        },
        other => Err(PluginError::InvalidAction(format!(
            "invalid value `{other}` for `{MOSAICO_ENABLED_PROP}` (expected boolean)"
        ))),
    }
}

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
                provides_note_actions: true,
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
            "mount_filters" => crate::mount_filters::edit_mount_filters(params_json),
            PATCH_MOUNT_OPTIONS_QUERY => crate::mount_filters::patch_mount_options(params_json),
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
            "session_properties" => {
                #[derive(serde::Deserialize, Default)]
                struct SessionPropertiesParams {
                    #[serde(default)]
                    handles: Vec<String>,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: SessionPropertiesParams = if params_json.trim().is_empty() {
                    SessionPropertiesParams::default()
                } else {
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid session_properties params JSON: {e}"
                        ))
                    })?
                };
                let relay = params
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let snapshot = self
                    .provider
                    .load_session_properties(&params.handles, relay);
                serde_json::to_vec(&snapshot)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "wait_session_properties" => {
                #[derive(serde::Deserialize, Default)]
                struct WaitSessionPropertiesParams {
                    #[serde(default)]
                    handles: Vec<String>,
                    #[serde(default)]
                    since_revision: String,
                    #[serde(default)]
                    timeout_ms: Option<u64>,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: WaitSessionPropertiesParams = if params_json.trim().is_empty() {
                    WaitSessionPropertiesParams::default()
                } else {
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid wait_session_properties params JSON: {e}"
                        ))
                    })?
                };
                let relay = params
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let timeout =
                    Duration::from_millis(params.timeout_ms.unwrap_or(20_000).clamp(50, 60_000));
                let result = self.provider.wait_session_properties(
                    &params.handles,
                    &params.since_revision,
                    timeout,
                    relay,
                )?;
                serde_json::to_vec(&result).map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico query: {other}"
            ))),
        }
    }

    fn owned_property_descriptors(&self) -> Vec<PluginPropertyDescriptor> {
        vec![
            PluginPropertyDescriptor {
                key: MOSAICO_ENABLED_PROP,
                label: "Mosaico",
                kind: PluginPropertyKind::Boolean,
                live_only: false,
            },
            PluginPropertyDescriptor {
                key: MOSAICO_AGENT_PROP,
                label: "Mosaico Agent",
                kind: PluginPropertyKind::Text,
                live_only: false,
            },
            PluginPropertyDescriptor {
                key: "mosaico:unanswered-questions",
                label: "Unanswered Questions",
                kind: PluginPropertyKind::Boolean,
                live_only: true,
            },
        ]
    }

    fn extract_note_properties(&self, entries: &[PluginNoteEntry]) -> Vec<(String, String)> {
        let mut out = Vec::new();
        for entry in entries {
            match entry.key.as_str() {
                MOSAICO_ENABLED_ENTRY_KEY => {
                    if let Ok(val) = serde_json::from_str::<serde_json::Value>(&entry.value_json)
                        && matches!(parse_enabled_value(&val), Ok(true))
                    {
                        out.push((MOSAICO_ENABLED_PROP.to_string(), "true".to_string()));
                    }
                }
                MOSAICO_AGENT_ENTRY_KEY => {
                    if let Ok(serde_json::Value::String(raw)) =
                        serde_json::from_str::<serde_json::Value>(&entry.value_json)
                        && let Ok(Some(handle)) = normalize_agent_handle(&raw)
                    {
                        out.push((MOSAICO_AGENT_PROP.to_string(), handle));
                    }
                }
                _ => {}
            }
        }
        out
    }

    fn note_action_descriptors(&self) -> Vec<PluginActionDescriptor> {
        vec![
            PluginActionDescriptor {
                action_id: "set_enabled".into(),
                title: "Set Mosaico Opt-In".into(),
                description: "Enable or disable Mosaico routing for a note.".into(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["enabled"],
                    "properties": { "enabled": { "type": "boolean" } }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "set_agent".into(),
                title: "Set Mosaico Agent".into(),
                description: "Bind or clear the Mosaico agent handle for a note.".into(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "properties": { "agent": { "type": ["string", "null"] } }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "set_property".into(),
                title: "Set Mosaico Property".into(),
                description:
                    "Set or clear a Mosaico-owned note property (`mosaico` or `mosaico-agent`)."
                        .into(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["key", "value"],
                    "properties": {
                        "key": { "type": "string", "enum": [MOSAICO_ENABLED_PROP, MOSAICO_AGENT_PROP] },
                        "value": {}
                    }
                }),
                produces_output: true,
            },
        ]
    }

    fn invoke_note_action(
        &self,
        _ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload_json: &str,
    ) -> Result<PluginNoteActionResult, PluginError> {
        let payload: serde_json::Value = if payload_json.trim().is_empty() {
            serde_json::json!({})
        } else {
            serde_json::from_str(payload_json)
                .map_err(|e| PluginError::InvalidAction(format!("invalid JSON payload: {e}")))?
        };
        match action_id {
            "set_enabled" => {
                let raw = payload.get("enabled").unwrap_or(&serde_json::Value::Null);
                let enabled = parse_enabled_value(raw)?;
                if enabled {
                    store.upsert_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY, "true")?;
                } else {
                    store.delete_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY)?;
                }
                Ok(PluginNoteActionResult {
                    ok: true,
                    payload_json: serde_json::json!({ "enabled": enabled }).to_string(),
                })
            }
            "set_agent" => {
                let raw = payload.get("agent").unwrap_or(&serde_json::Value::Null);
                let normalized = match raw {
                    serde_json::Value::Null => None,
                    serde_json::Value::String(s) => normalize_agent_handle(s)?,
                    other => {
                        return Err(PluginError::InvalidAction(format!(
                            "invalid value `{other}` for `{MOSAICO_AGENT_PROP}` (expected string or null)"
                        )));
                    }
                };
                if let Some(ref handle) = normalized {
                    let encoded = serde_json::to_string(handle)
                        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
                    store.upsert_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY, &encoded)?;
                } else {
                    store.delete_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY)?;
                }
                Ok(PluginNoteActionResult {
                    ok: true,
                    payload_json: serde_json::json!({ "agent": normalized }).to_string(),
                })
            }
            "set_property" => {
                let key = payload
                    .get("key")
                    .and_then(serde_json::Value::as_str)
                    .map(|k| k.trim().to_ascii_lowercase())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing string `key` in set_property".into())
                    })?;
                let value = payload.get("value").unwrap_or(&serde_json::Value::Null);
                match key.as_str() {
                    MOSAICO_ENABLED_PROP => {
                        let enabled = parse_enabled_value(value)?;
                        if enabled {
                            store.upsert_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY, "true")?;
                        } else {
                            store.delete_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY)?;
                        }
                        Ok(PluginNoteActionResult {
                            ok: true,
                            payload_json: serde_json::json!({
                                "key": MOSAICO_ENABLED_PROP,
                                "value": if enabled { serde_json::Value::String("true".into()) } else { serde_json::Value::Null },
                            })
                            .to_string(),
                        })
                    }
                    MOSAICO_AGENT_PROP => {
                        let normalized = match value {
                            serde_json::Value::Null => None,
                            serde_json::Value::String(s) => normalize_agent_handle(s)?,
                            other => {
                                return Err(PluginError::InvalidAction(format!(
                                    "invalid value `{other}` for `{MOSAICO_AGENT_PROP}` (expected string or null)"
                                )));
                            }
                        };
                        if let Some(ref handle) = normalized {
                            let encoded = serde_json::to_string(handle)
                                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
                            store.upsert_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY, &encoded)?;
                        } else {
                            store.delete_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY)?;
                        }
                        Ok(PluginNoteActionResult {
                            ok: true,
                            payload_json: serde_json::json!({
                                "key": MOSAICO_AGENT_PROP,
                                "value": normalized,
                            })
                            .to_string(),
                        })
                    }
                    other => Err(PluginError::InvalidAction(format!(
                        "Mosaico plugin does not own property `{other}`"
                    ))),
                }
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico note action: {other}"
            ))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;
    use std::sync::Mutex;

    struct MemNoteStore {
        entries: Mutex<BTreeMap<(String, String), String>>,
    }

    impl MemNoteStore {
        fn new() -> Self {
            Self {
                entries: Mutex::new(BTreeMap::new()),
            }
        }
    }

    impl PluginNoteStore for MemNoteStore {
        fn note_logical_path(&self) -> &str {
            "/projects/spiti/work/test"
        }
        fn read_entries(&self, plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError> {
            let guard = self.entries.lock().unwrap();
            Ok(guard
                .iter()
                .filter(|((pid, _), _)| pid == plugin_id)
                .map(|((_, k), v)| PluginNoteEntry {
                    key: k.clone(),
                    value_json: v.clone(),
                })
                .collect())
        }
        fn read_entry(&self, plugin_id: &str, key: &str) -> Result<Option<String>, PluginError> {
            Ok(self
                .entries
                .lock()
                .unwrap()
                .get(&(plugin_id.to_string(), key.to_string()))
                .cloned())
        }
        fn upsert_entry(
            &self,
            plugin_id: &str,
            key: &str,
            value_json: &str,
        ) -> Result<(), PluginError> {
            self.entries.lock().unwrap().insert(
                (plugin_id.to_string(), key.to_string()),
                value_json.to_string(),
            );
            Ok(())
        }
        fn delete_entry(&self, plugin_id: &str, key: &str) -> Result<bool, PluginError> {
            Ok(self
                .entries
                .lock()
                .unwrap()
                .remove(&(plugin_id.to_string(), key.to_string()))
                .is_some())
        }
        fn create_text_anchor(
            &self,
            _utf16_start: u32,
            _utf16_end: u32,
        ) -> Result<spiti_plugin_api::TextAnchor, PluginError> {
            Err(PluginError::InvalidAction("unused".into()))
        }
        fn resolve_text_anchors(
            &self,
            _anchors: &[spiti_plugin_api::TextAnchor],
        ) -> Result<Vec<spiti_plugin_api::ResolvedTextAnchor>, PluginError> {
            Err(PluginError::InvalidAction("unused".into()))
        }
    }

    fn test_ctx() -> PluginNoteActionContext {
        PluginNoteActionContext {
            group_id: "personal".into(),
            logical_path: "/projects/spiti/work/test".into(),
            author: "pablo".into(),
            role: "owner".into(),
        }
    }

    #[test]
    fn mosaico_owned_properties_roundtrip_and_clear() {
        let plugin = MosaicoPlugin::new();
        let store = MemNoteStore::new();
        let ctx = test_ctx();

        plugin
            .invoke_note_action(&ctx, &store, "set_enabled", r#"{"enabled": true}"#)
            .unwrap();
        plugin
            .invoke_note_action(&ctx, &store, "set_agent", r#"{"agent": "@Vale-700-Agy"}"#)
            .unwrap();

        let entries = store.read_entries("mosaico").unwrap();
        let props = plugin.extract_note_properties(&entries);
        assert!(props.contains(&("mosaico".into(), "true".into())));
        assert!(props.contains(&("mosaico-agent".into(), "vale-700-agy".into())));

        // Clear via set_property
        plugin
            .invoke_note_action(
                &ctx,
                &store,
                "set_property",
                r#"{"key":"mosaico","value":false}"#,
            )
            .unwrap();
        plugin
            .invoke_note_action(
                &ctx,
                &store,
                "set_property",
                r#"{"key":"mosaico-agent","value":null}"#,
            )
            .unwrap();
        let entries = store.read_entries("mosaico").unwrap();
        assert!(plugin.extract_note_properties(&entries).is_empty());
    }

    #[test]
    fn mosaico_rejects_invalid_agent_handle() {
        let plugin = MosaicoPlugin::new();
        let store = MemNoteStore::new();
        let ctx = test_ctx();
        let err = plugin
            .invoke_note_action(&ctx, &store, "set_agent", r#"{"agent": "bad handle!"}"#)
            .unwrap_err();
        assert!(matches!(err, PluginError::InvalidAction(_)));
    }
}
