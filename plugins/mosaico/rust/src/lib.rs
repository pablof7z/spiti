//! Compiled Mosaico plugin (`plugins/mosaico/rust`).
//!
//! Speaks NIP-29 directly to the configured Mosaico relay using Fava2 so it
//! works identically on iPhone, iPad, Mac Catalyst, and daemon without
//! requiring a local Mosaico daemon on the device.

pub mod actions;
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
            "inspect_action" => {
                let action: crate::actions::MosaicoAction = serde_json::from_str(params_json)
                    .map_err(|e| {
                        PluginError::InvalidAction(format!("invalid inspect_action params: {e}"))
                    })?;
                let inspection = crate::actions::inspect_action(action);
                serde_json::to_vec(&inspection)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "preview_action" => {
                #[derive(serde::Deserialize)]
                struct PreviewParams {
                    prompt: String,
                    #[serde(default)]
                    context: crate::actions::ActionRenderContext,
                }
                let mut params: PreviewParams = serde_json::from_str(params_json).map_err(|e| {
                    PluginError::InvalidAction(format!("invalid preview_action params: {e}"))
                })?;
                if params.context.invocation_context.is_none() {
                    params.context.invocation_context =
                        Some(spiti_plugin_api::CommandInvocationContext::Editor {
                            selection: params.context.selection.clone(),
                            cursor_offset: params.context.selection_offset,
                        });
                }
                let rendered =
                    crate::actions::render_action_prompt(&params.prompt, &params.context)?;
                serde_json::to_vec(&serde_json::json!({ "rendered": rendered }))
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "read_channel" => {
                #[derive(serde::Deserialize)]
                struct ReadChannelParams {
                    channel: String,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: ReadChannelParams = serde_json::from_str(params_json).map_err(|e| {
                    PluginError::InvalidAction(format!("invalid read_channel params JSON: {e}"))
                })?;
                let rel_path = direct_channel_rel_path(&params.channel)?;
                let ctx = direct_provider_context(params.relay.as_deref());
                let artifact = self.provider.read(&ctx, &rel_path)?;
                let payload_val: serde_json::Value = serde_json::from_slice(&artifact.bytes)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
                serde_json::to_vec(&serde_json::json!({
                    "cursor": artifact.cursor,
                    "payload": payload_val,
                }))
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "poll_channel" => {
                #[derive(serde::Deserialize)]
                struct PollChannelParams {
                    channel: String,
                    #[serde(default)]
                    since_cursor: Option<String>,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: PollChannelParams = serde_json::from_str(params_json).map_err(|e| {
                    PluginError::InvalidAction(format!("invalid poll_channel params JSON: {e}"))
                })?;
                let rel_path = direct_channel_rel_path(&params.channel)?;
                let ctx = direct_provider_context(params.relay.as_deref());
                let delta = self.provider.poll_delta(
                    &ctx,
                    &rel_path,
                    params.since_cursor.as_deref(),
                    std::time::Duration::from_secs(25),
                )?;
                let envelope = match delta {
                    Some(d) => {
                        let payload_val = d.payload.as_ref().and_then(|p| {
                            serde_json::from_slice::<serde_json::Value>(&p.bytes).ok()
                        });
                        serde_json::json!({
                            "changed": true,
                            "cursor": d.cursor,
                            "payload": payload_val,
                        })
                    }
                    None => serde_json::json!({ "changed": false }),
                };
                serde_json::to_vec(&envelope)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico query: {other}"
            ))),
        }
    }

    fn invoke_plugin_action(
        &self,
        action_id: &str,
        params_json: &str,
    ) -> Result<spiti_plugin_api::PluginGlobalActionResult, PluginError> {
        let provider_action_id = match action_id {
            "send_channel_message" => "send_to_session",
            "answer_channel_question" => "answer_question",
            other => {
                return Err(PluginError::NotFound(format!(
                    "unsupported Mosaico plugin action: {other}"
                )));
            }
        };
        let parsed: serde_json::Value = serde_json::from_str(params_json).map_err(|e| {
            PluginError::InvalidAction(format!("invalid {action_id} params JSON: {e}"))
        })?;
        let channel = parsed
            .get("channel")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| PluginError::InvalidAction("missing required `channel`".into()))?;
        let relay = parsed
            .get("relay")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let rel_path = direct_channel_rel_path(channel)?;
        let ctx = direct_provider_context(relay);
        let res = self.provider.invoke(
            &ctx,
            &rel_path,
            spiti_plugin_api::ProviderAction {
                action_id: provider_action_id.to_string(),
                payload_json: params_json.to_string(),
            },
        )?;
        let updated_payload = res.updated_payload.as_ref().and_then(|p| {
            let val = serde_json::from_slice::<serde_json::Value>(&p.bytes).ok()?;
            Some(serde_json::json!({
                "cursor": p.cursor,
                "payload": val,
            }))
        });
        Ok(spiti_plugin_api::PluginGlobalActionResult {
            ok: res.ok,
            message: res.message,
            payload_json: updated_payload
                .map(|v| v.to_string())
                .unwrap_or_else(|| "{}".to_string()),
        })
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
            PluginActionDescriptor {
                action_id: "send-action".into(),
                title: "Send Mosaico Action".into(),
                description: "Render a configured Mosaico Action prompt for a note and dispatch it to an agent over NIP-29.".into(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["action", "agent"],
                    "properties": {
                        "action": { "type": "string" },
                        "agent": { "type": "string" },
                        "selection": { "type": ["string", "null"] },
                        "selection_offset": { "type": ["integer", "null"] },
                        "workspace": { "type": ["string", "null"] },
                        "relay": { "type": ["string", "null"] }
                    },
                    "additionalProperties": { "type": "string" }
                }),
                produces_output: true,
            },
        ]
    }

    fn invoke_note_action(
        &self,
        ctx: &PluginNoteActionContext,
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
            "send-action" => {
                let raw_action_id = payload
                    .get("action")
                    .and_then(serde_json::Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing required `action` parameter".into())
                    })?;
                let raw_agent = payload
                    .get("agent")
                    .and_then(serde_json::Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing required `agent` parameter".into())
                    })?;
                let agent = normalize_agent_handle(raw_agent)?.ok_or_else(|| {
                    PluginError::InvalidAction("missing required `agent` parameter".into())
                })?;

                let group_settings =
                    crate::actions::parse_group_settings(ctx.group_settings_json.as_deref())?;
                let action = group_settings
                    .actions
                    .iter()
                    .find(|a| {
                        a.id.eq_ignore_ascii_case(raw_action_id)
                            || a.title.eq_ignore_ascii_case(raw_action_id)
                    })
                    .ok_or_else(|| {
                        PluginError::NotFound(format!(
                            "Mosaico action `{raw_action_id}` not configured in group settings"
                        ))
                    })?;

                let mut inputs = std::collections::BTreeMap::new();
                if let Some(obj) = payload.as_object() {
                    for (k, v) in obj {
                        if k.starts_with("ask_")
                            && let Some(s) = v.as_str()
                        {
                            inputs.insert(k.clone(), s.to_string());
                        }
                    }
                }

                let selection = payload
                    .get("selection")
                    .and_then(serde_json::Value::as_str)
                    .map(ToString::to_string);
                let selection_offset = payload
                    .get("selection_offset")
                    .and_then(serde_json::Value::as_u64)
                    .map(|n| n as usize);
                let invocation_context = ctx.invocation_context.clone().or_else(|| {
                    Some(spiti_plugin_api::CommandInvocationContext::Editor {
                        selection: selection.clone(),
                        cursor_offset: selection_offset,
                    })
                });
                let render_ctx = crate::actions::ActionRenderContext {
                    path: ctx.logical_path.clone(),
                    group: ctx.group_id.clone(),
                    selection,
                    selection_offset,
                    invocation_context,
                    inputs,
                };
                let rendered = crate::actions::render_action(action, &render_ctx)?;
                let workspace = payload
                    .get("workspace")
                    .and_then(serde_json::Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let relay = payload
                    .get("relay")
                    .and_then(serde_json::Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty());

                let dispatched = self
                    .provider
                    .dispatch_action_prompt(&agent, &rendered, workspace, relay)?;

                Ok(PluginNoteActionResult {
                    ok: true,
                    payload_json: serde_json::json!({
                        "action_id": action.id,
                        "agent": dispatched.agent,
                        "channel": dispatched.channel,
                        "uri": dispatched.uri,
                        "event_id": dispatched.event_id,
                        "dispatched_new_session": dispatched.dispatched_new_session,
                    })
                    .to_string(),
                })
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico note action: {other}"
            ))),
        }
    }
}

fn direct_channel_rel_path(raw_channel: &str) -> Result<String, PluginError> {
    let trimmed = raw_channel.trim().trim_start_matches('#').trim_matches('/');
    if trimmed.is_empty() {
        return Err(PluginError::InvalidAction("channel cannot be empty".into()));
    }
    Ok(format!("channels/{trimmed}"))
}

fn direct_provider_context(relay: Option<&str>) -> spiti_plugin_api::ProviderContext {
    let options_json = match relay {
        Some(r) => serde_json::json!({ "relay": r }).to_string(),
        None => "{}".to_string(),
    };
    spiti_plugin_api::ProviderContext {
        group_id: "direct".to_string(),
        mount_id: "direct".to_string(),
        options_json,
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
            group_settings_json: None,
            invocation_context: None,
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
