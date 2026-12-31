//! Compiled Mosaico plugin (`plugins/mosaico/rust`).
//!
//! Speaks NIP-29 directly to the configured Mosaico relay using Fava2 so it
//! works identically on iPhone, iPad, Mac Catalyst, and daemon without
//! requiring a local Mosaico daemon on the device.

pub mod actions;
pub mod client;
mod mount_filters;
pub mod provider;
pub mod roster;
pub mod signer;

use std::collections::BTreeMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::de::{self, Deserializer, MapAccess, Visitor};
use serde::{Deserialize, Serialize};
use spiti_plugin_api::{
    CommandExecutionMode, CommandOutputField, CommandScope, JsonObject, PathProvider,
    PluginActionDescriptor, PluginCapabilities, PluginDescriptor, PluginError,
    PluginNoteActionContext, PluginNoteEntry, PluginNoteStore, PluginPropertyDescriptor,
    PluginPropertyKind, PluginRevisionStream, SpitiRustPlugin,
};
use tokio::sync::watch;

/// Canonical plugin-owned property keys for Mosaico.
pub const MOSAICO_ENABLED_PROP: &str = "mosaico";
pub const MOSAICO_AGENT_PROP: &str = "mosaico-agent";

/// Internal sidecar entry keys stored under `plugin:mosaico` in `plugin/<note_uuid>`.
pub const MOSAICO_ENABLED_ENTRY_KEY: &str = "enabled";
pub const MOSAICO_AGENT_ENTRY_KEY: &str = "agent";

const ACTION_URI_FIELD: &str = "uri";
const ACTION_AGENT_FIELD: &str = "agent";
const ACTION_CHANNEL_FIELD: &str = "channel";

fn send_action_output_fields() -> Vec<CommandOutputField> {
    [
        (ACTION_URI_FIELD, "Channel URI", "uri"),
        (ACTION_AGENT_FIELD, "Agent", "string"),
        (ACTION_CHANNEL_FIELD, "Channel", "string"),
    ]
    .map(|(id, label, semantic_type)| CommandOutputField {
        id: id.into(),
        label: label.into(),
        semantic_type: semantic_type.into(),
        may_be_missing: true,
    })
    .into()
}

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

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
struct FlexibleBool(bool);

impl<'de> Deserialize<'de> for FlexibleBool {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct FlexibleBoolVisitor;

        impl<'de> Visitor<'de> for FlexibleBoolVisitor {
            type Value = FlexibleBool;

            fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                formatter.write_str("a boolean, null, or boolean string")
            }

            fn visit_bool<E: de::Error>(self, value: bool) -> Result<Self::Value, E> {
                Ok(FlexibleBool(value))
            }

            fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(FlexibleBool(false))
            }

            fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(FlexibleBool(false))
            }

            fn visit_str<E: de::Error>(self, value: &str) -> Result<Self::Value, E> {
                match value.trim().to_ascii_lowercase().as_str() {
                    "" | "false" | "0" | "no" => Ok(FlexibleBool(false)),
                    "true" | "1" | "yes" => Ok(FlexibleBool(true)),
                    other => Err(E::custom(format!(
                        "invalid boolean value `{other}` for `{MOSAICO_ENABLED_PROP}`"
                    ))),
                }
            }
        }

        deserializer.deserialize_any(FlexibleBoolVisitor)
    }
}

#[derive(Debug, Default, Deserialize)]
struct CatalogQueryParams {
    #[serde(default)]
    relay: Option<String>,
}

#[derive(Debug, Deserialize)]
struct SetEnabledPayload {
    #[serde(default)]
    enabled: FlexibleBool,
}

#[derive(Debug, Deserialize)]
struct SetAgentPayload {
    #[serde(default)]
    agent: Option<String>,
}

#[derive(Debug, Deserialize)]
struct SetPropertyPayload {
    key: String,
    #[serde(default)]
    value: serde_json::Value,
}

#[derive(Debug)]
struct SendActionPayload {
    action: String,
    agent: String,
    selection: Option<String>,
    selection_offset: Option<usize>,
    workspace: Option<String>,
    relay: Option<String>,
    inputs: BTreeMap<String, String>,
}

impl<'de> Deserialize<'de> for SendActionPayload {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct SendActionVisitor;

        impl<'de> Visitor<'de> for SendActionVisitor {
            type Value = SendActionPayload;

            fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                formatter.write_str("a send-action JSON object")
            }

            fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<Self::Value, M::Error> {
                let mut action: Option<String> = None;
                let mut agent: Option<String> = None;
                let mut selection: Option<String> = None;
                let mut selection_offset: Option<usize> = None;
                let mut workspace: Option<String> = None;
                let mut relay: Option<String> = None;
                let mut inputs = BTreeMap::new();

                while let Some(key) = map.next_key::<String>()? {
                    match key.as_str() {
                        "action" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            action = val.and_then(|v| v.as_str().map(ToString::to_string));
                        }
                        "agent" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            agent = val.and_then(|v| v.as_str().map(ToString::to_string));
                        }
                        "selection" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            selection = val.and_then(|v| v.as_str().map(ToString::to_string));
                        }
                        "selection_offset" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            selection_offset = val.and_then(|v| v.as_u64()).map(|n| n as usize);
                        }
                        "workspace" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            workspace = val.and_then(|v| v.as_str().map(ToString::to_string));
                        }
                        "relay" => {
                            let val: Option<serde_json::Value> = map.next_value()?;
                            relay = val.and_then(|v| v.as_str().map(ToString::to_string));
                        }
                        other if other.starts_with("ask_") => {
                            let val: serde_json::Value = map.next_value()?;
                            if let Some(s) = val.as_str() {
                                inputs.insert(key, s.to_string());
                            }
                        }
                        _ => {
                            let _: serde_json::Value = map.next_value()?;
                        }
                    }
                }

                let action = action
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToString::to_string)
                    .ok_or_else(|| de::Error::custom("missing required `action` parameter"))?;
                let agent = agent
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToString::to_string)
                    .ok_or_else(|| de::Error::custom("missing required `agent` parameter"))?;

                Ok(SendActionPayload {
                    action,
                    agent,
                    selection,
                    selection_offset,
                    workspace,
                    relay,
                    inputs,
                })
            }
        }

        deserializer.deserialize_map(SendActionVisitor)
    }
}

enum MosaicoNoteAction {
    SetEnabled(SetEnabledPayload),
    SetAgent(SetAgentPayload),
    SetProperty(SetPropertyPayload),
    SendAction(SendActionPayload),
}

impl MosaicoNoteAction {
    fn decode(action_id: &str, payload: &serde_json::Value) -> Result<Self, PluginError> {
        match action_id {
            "set_enabled" => SetEnabledPayload::deserialize(payload)
                .map(Self::SetEnabled)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "set_agent" => SetAgentPayload::deserialize(payload)
                .map(Self::SetAgent)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "set_property" => SetPropertyPayload::deserialize(payload)
                .map(Self::SetProperty)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "send-action" => SendActionPayload::deserialize(payload)
                .map(Self::SendAction)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico note action: {other}"
            ))),
        }
    }
}

fn apply_enabled(store: &dyn PluginNoteStore, enabled: bool) -> Result<(), PluginError> {
    if enabled {
        store.upsert_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY, "true")?;
    } else {
        store.delete_entry("mosaico", MOSAICO_ENABLED_ENTRY_KEY)?;
    }
    Ok(())
}

fn apply_agent(
    store: &dyn PluginNoteStore,
    raw_agent: Option<&str>,
) -> Result<Option<String>, PluginError> {
    let normalized = match raw_agent {
        None => None,
        Some(s) => normalize_agent_handle(s)?,
    };
    if let Some(ref handle) = normalized {
        let encoded = serde_json::to_string(handle)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        store.upsert_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY, &encoded)?;
    } else {
        store.delete_entry("mosaico", MOSAICO_AGENT_ENTRY_KEY)?;
    }
    Ok(normalized)
}

#[derive(Serialize)]
struct DirectReadChannelResponse {
    cursor: String,
    payload: crate::provider::MosaicoChannelPayloadDto,
}

use crate::client::MosaicoNip29Client;
use crate::provider::MosaicoPathProvider;
use crate::signer::MosaicoLocalConfig;

struct SessionRosterStream {
    rx: watch::Receiver<u64>,
}

impl PluginRevisionStream for SessionRosterStream {
    fn initial_revision(&mut self) -> Result<Option<u64>, PluginError> {
        Ok(Some(*self.rx.borrow_and_update()))
    }

    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>> {
        Box::pin(async move {
            match self.rx.changed().await {
                Ok(()) => Ok(Some(*self.rx.borrow_and_update())),
                Err(_) => Ok(None),
            }
        })
    }
}

/// Root compiled Rust plugin for Mosaico.
pub struct MosaicoPlugin {
    provider: Arc<MosaicoPathProvider>,
    action_projection: std::sync::Mutex<crate::actions::MosaicoActionProjection>,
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
            action_projection: std::sync::Mutex::new(
                crate::actions::MosaicoActionProjection::default(),
            ),
        }
    }

    pub fn with_client(client: Arc<MosaicoNip29Client>) -> Self {
        Self {
            provider: Arc::new(MosaicoPathProvider::new(client)),
            action_projection: std::sync::Mutex::new(
                crate::actions::MosaicoActionProjection::default(),
            ),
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

    fn on_plugin_settings_changed(&self, revision: u64, settings: Option<&JsonObject>) {
        if let Ok(mut proj) = self.action_projection.lock() {
            proj.apply_settings(revision, settings);
        }
    }

    fn mutate_plugin_settings(
        &self,
        mutation_id: &str,
        params_json: &str,
        current: Option<&JsonObject>,
    ) -> Result<Option<JsonObject>, PluginError> {
        crate::actions::mutate_actions_settings(mutation_id, params_json, current)
    }

    fn patch_mount_options(
        &self,
        original: &JsonObject,
        current: &JsonObject,
        edits_json: &str,
    ) -> Result<JsonObject, PluginError> {
        crate::mount_filters::patch_mount_options(original, current, edits_json)
    }

    fn query_plugin(&self, query_id: &str, params_json: &str) -> Result<Vec<u8>, PluginError> {
        match query_id {
            "mount_filters" => crate::mount_filters::edit_mount_filters(params_json),
            "catalog" => {
                let params: CatalogQueryParams = if params_json.trim().is_empty() {
                    CatalogQueryParams::default()
                } else {
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!("invalid catalog params JSON: {e}"))
                    })?
                };
                let relay_override = params
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let catalog = self.provider.load_catalog(relay_override)?;
                serde_json::to_vec(&catalog)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "session_properties_delta" => {
                #[derive(serde::Deserialize, Default)]
                struct SessionPropertiesDeltaParams {
                    #[serde(default)]
                    handles: Vec<String>,
                    #[serde(default)]
                    since_revision: u64,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: SessionPropertiesDeltaParams = if params_json.trim().is_empty() {
                    SessionPropertiesDeltaParams::default()
                } else {
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid session_properties_delta params JSON: {e}"
                        ))
                    })?
                };
                let relay = params
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let delta = self.provider.session_properties_delta(
                    &params.handles,
                    params.since_revision,
                    relay,
                );
                serde_json::to_vec(&delta).map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "actions_projection_delta" => {
                #[derive(serde::Deserialize, Default)]
                struct DeltaParams {
                    #[serde(default)]
                    since_revision: u64,
                }
                let params: DeltaParams = if params_json.trim().is_empty() {
                    DeltaParams::default()
                } else {
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid actions_projection_delta params: {e}"
                        ))
                    })?
                };
                let delta = self
                    .action_projection
                    .lock()
                    .map_err(|_| {
                        PluginError::ProviderFailure("action projection lock poisoned".into())
                    })?
                    .delta(params.since_revision);
                serde_json::to_vec(&delta).map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "inspect_invoked_action" => {
                #[derive(serde::Deserialize)]
                struct InspectionRequest {
                    action_id: String,
                    has_selection: bool,
                }
                let request: InspectionRequest = serde_json::from_str(params_json)
                    .map_err(|error| PluginError::InvalidAction(error.to_string()))?;
                let action = self
                    .action_projection
                    .lock()
                    .map_err(|_| {
                        PluginError::ProviderFailure("action projection lock poisoned".into())
                    })?
                    .resolve_action(&request.action_id)
                    .ok_or_else(|| PluginError::NotFound(request.action_id.clone()))?;
                let inspection =
                    crate::actions::inspect_invoked_action(action, request.has_selection)?;
                serde_json::to_vec(&inspection)
                    .map_err(|error| PluginError::ProviderFailure(error.to_string()))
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
                let (payload, cursor) = self
                    .provider
                    .read_direct_channel(&params.channel, params.relay.as_deref())?;
                serde_json::to_vec(&DirectReadChannelResponse { cursor, payload })
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            "read_channel_delta" => {
                #[derive(serde::Deserialize)]
                struct ReadChannelDeltaParams {
                    channel: String,
                    #[serde(default)]
                    relay: Option<String>,
                    #[serde(default)]
                    since_created_at: u64,
                }
                let params: ReadChannelDeltaParams =
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid read_channel_delta params JSON: {e}"
                        ))
                    })?;
                let (payload, cursor) = self.provider.read_direct_channel_delta(
                    &params.channel,
                    params.relay.as_deref(),
                    params.since_created_at,
                )?;
                serde_json::to_vec(&DirectReadChannelResponse { cursor, payload })
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico query: {other}"
            ))),
        }
    }

    fn open_stream(
        &self,
        stream_id: &str,
        params_json: &str,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        match stream_id {
            "session_roster" => Ok(Box::new(SessionRosterStream {
                rx: self.provider.subscribe_roster(),
            })),
            "conversation" => {
                #[derive(serde::Deserialize)]
                struct ConversationStreamParams {
                    channel: String,
                    #[serde(default)]
                    relay: Option<String>,
                }
                let params: ConversationStreamParams =
                    serde_json::from_str(params_json).map_err(|e| {
                        PluginError::InvalidAction(format!(
                            "invalid conversation stream params JSON: {e}"
                        ))
                    })?;
                let relay = params
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                self.provider
                    .open_direct_channel_stream(&params.channel, relay)
            }
            other => Err(PluginError::NotFound(format!(
                "unsupported Mosaico stream: {other}"
            ))),
        }
    }

    fn invoke_plugin_action(
        &self,
        action_id: &str,
        params_json: &str,
    ) -> Result<spiti_plugin_api::ProviderActionResult, PluginError> {
        self.provider.invoke_direct_channel(action_id, params_json)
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
                    if matches!(
                        serde_json::from_str::<FlexibleBool>(&entry.value_json),
                        Ok(FlexibleBool(true))
                    ) {
                        out.push((MOSAICO_ENABLED_PROP.to_string(), "true".to_string()));
                    }
                }
                MOSAICO_AGENT_ENTRY_KEY => {
                    if let Ok(raw) = serde_json::from_str::<String>(&entry.value_json)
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
                output_fields: Vec::new(),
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
                output_fields: Vec::new(),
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
                output_fields: Vec::new(),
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
                output_fields: send_action_output_fields(),
            },
        ]
    }

    fn invoke_note_action(
        &self,
        ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload: &serde_json::Value,
    ) -> Result<serde_json::Value, PluginError> {
        match MosaicoNoteAction::decode(action_id, payload)? {
            MosaicoNoteAction::SetEnabled(SetEnabledPayload { enabled }) => {
                apply_enabled(store, enabled.0)?;
                Ok(serde_json::json!({ "enabled": enabled.0 }))
            }
            MosaicoNoteAction::SetAgent(SetAgentPayload { agent }) => {
                let normalized = apply_agent(store, agent.as_deref())?;
                Ok(serde_json::json!({ "agent": normalized }))
            }
            MosaicoNoteAction::SetProperty(SetPropertyPayload { key, value }) => {
                let key = key.trim().to_ascii_lowercase();
                match key.as_str() {
                    MOSAICO_ENABLED_PROP => {
                        let enabled = FlexibleBool::deserialize(&value)
                            .map_err(|e| PluginError::InvalidAction(e.to_string()))?
                            .0;
                        apply_enabled(store, enabled)?;
                        Ok(serde_json::json!({
                            "key": MOSAICO_ENABLED_PROP,
                            "value": if enabled { serde_json::Value::String("true".into()) } else { serde_json::Value::Null },
                        }))
                    }
                    MOSAICO_AGENT_PROP => {
                        let raw_agent = Option::<String>::deserialize(&value).map_err(|_| {
                            PluginError::InvalidAction(format!(
                                "invalid value `{value}` for `{MOSAICO_AGENT_PROP}` (expected string or null)"
                            ))
                        })?;
                        let normalized = apply_agent(store, raw_agent.as_deref())?;
                        Ok(serde_json::json!({
                            "key": MOSAICO_AGENT_PROP,
                            "value": normalized,
                        }))
                    }
                    other => Err(PluginError::InvalidAction(format!(
                        "Mosaico plugin does not own property `{other}`"
                    ))),
                }
            }
            MosaicoNoteAction::SendAction(send) => {
                let agent = normalize_agent_handle(&send.agent)?.ok_or_else(|| {
                    PluginError::InvalidAction("missing required `agent` parameter".into())
                })?;

                let projected_action = self
                    .action_projection
                    .lock()
                    .ok()
                    .and_then(|proj| proj.resolve_action(&send.action));
                let action = match projected_action {
                    Some(found) => found,
                    None => {
                        let group_settings: crate::actions::MosaicoGroupSettings =
                            match &ctx.group_settings {
                                Some(obj) => obj.deserialize().map_err(|e| {
                                    PluginError::InvalidConfig(format!(
                                        "invalid Mosaico group settings JSON: {e}"
                                    ))
                                })?,
                                None => crate::actions::MosaicoGroupSettings::default(),
                            };
                        group_settings
                            .resolve_action(&send.action)
                            .cloned()
                            .ok_or_else(|| {
                                PluginError::NotFound(format!(
                                    "Mosaico action `{}` not configured in group settings",
                                    send.action
                                ))
                            })?
                    }
                };

                let invocation_context = ctx.invocation_context.clone().or_else(|| {
                    Some(spiti_plugin_api::CommandInvocationContext::Editor {
                        selection: send.selection.clone(),
                        cursor_offset: send.selection_offset,
                    })
                });
                let render_ctx = crate::actions::ActionRenderContext {
                    path: ctx.logical_path.clone(),
                    group: ctx.group_id.clone(),
                    selection: send.selection,
                    selection_offset: send.selection_offset,
                    invocation_context,
                    inputs: send.inputs,
                };
                let rendered = crate::actions::render_action(&action, &render_ctx)?;
                let workspace = send
                    .workspace
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let relay = send
                    .relay
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());

                let dispatched = self
                    .provider
                    .dispatch_action_prompt(&agent, &rendered, workspace, relay)?;

                Ok(serde_json::json!({
                    "action_id": action.id,
                    (ACTION_AGENT_FIELD): dispatched.agent,
                    (ACTION_CHANNEL_FIELD): dispatched.channel,
                    (ACTION_URI_FIELD): dispatched.uri,
                    "event_id": dispatched.event_id,
                    "dispatched_new_session": dispatched.dispatched_new_session,
                }))
            }
        }
    }
}

fn map_plugin_error(error: PluginError) -> spiti_extension_core::ExtensionError {
    match error {
        PluginError::NotFound(detail) => spiti_extension_core::ExtensionError::NotFound(detail),
        PluginError::CapabilityDenied(detail) => {
            spiti_extension_core::ExtensionError::CapabilityDenied(detail)
        }
        PluginError::InvalidConfig(detail) => {
            spiti_extension_core::ExtensionError::InvalidConfig(detail)
        }
        PluginError::InvalidAction(detail) => {
            spiti_extension_core::ExtensionError::InvalidInput(detail)
        }
        PluginError::ProviderFailure(detail) => {
            spiti_extension_core::ExtensionError::ProviderFailure(detail)
        }
    }
}

impl MosaicoPlugin {
    pub fn update_local_config_typed(
        &self,
        relay: Option<String>,
        nsec: Option<String>,
    ) -> Result<(), spiti_extension_core::ExtensionError> {
        let normalized = MosaicoLocalConfig { relay, nsec }.normalized();
        if let Some(relay) = normalized.relay.as_deref() {
            fava_primitives::RelayUrl::parse(relay).map_err(|e| {
                spiti_extension_core::ExtensionError::InvalidConfig(format!(
                    "Invalid Mosaico relay URL `{relay}`: {e}"
                ))
            })?;
        }
        if let Some(nsec) = normalized.nsec.as_deref() {
            crate::signer::parse_local_signer(nsec).map_err(map_plugin_error)?;
        }
        self.provider.update_local_config(normalized);
        Ok(())
    }

    pub fn load_catalog_typed(
        &self,
        relay: Option<&str>,
    ) -> Result<crate::provider::MosaicoCatalogDto, spiti_extension_core::ExtensionError> {
        let relay_override = relay.map(str::trim).filter(|s| !s.is_empty());
        self.provider
            .load_catalog(relay_override)
            .map_err(map_plugin_error)
    }

    pub fn read_direct_channel_typed(
        &self,
        channel: &str,
        relay: Option<&str>,
    ) -> Result<
        (crate::provider::MosaicoChannelPayloadDto, String),
        spiti_extension_core::ExtensionError,
    > {
        self.provider
            .read_direct_channel(channel, relay)
            .map_err(map_plugin_error)
    }

    pub fn read_direct_channel_delta_typed(
        &self,
        channel: &str,
        relay: Option<&str>,
        since_created_at: u64,
    ) -> Result<
        (crate::provider::MosaicoChannelPayloadDto, String),
        spiti_extension_core::ExtensionError,
    > {
        self.provider
            .read_direct_channel_delta(channel, relay, since_created_at)
            .map_err(map_plugin_error)
    }

    pub fn session_properties_delta_typed(
        &self,
        handles: &[String],
        since_revision: u64,
        relay: Option<&str>,
    ) -> crate::roster::MosaicoSessionPropertiesDeltaDto {
        let relay = relay.map(str::trim).filter(|s| !s.is_empty());
        self.provider
            .session_properties_delta(handles, since_revision, relay)
    }

    pub fn actions_projection_delta_typed(
        &self,
        since_revision: u64,
    ) -> Result<crate::actions::MosaicoActionProjectionDeltaDto, spiti_extension_core::ExtensionError>
    {
        Ok(self
            .action_projection
            .lock()
            .map_err(|_| {
                spiti_extension_core::ExtensionError::ProviderFailure(
                    "action projection lock poisoned".into(),
                )
            })?
            .delta(since_revision))
    }

    pub fn inspect_invoked_action_typed(
        &self,
        action_id: &str,
        has_selection: bool,
    ) -> Result<crate::actions::ActionInspection, spiti_extension_core::ExtensionError> {
        let action = self
            .action_projection
            .lock()
            .map_err(|_| {
                spiti_extension_core::ExtensionError::ProviderFailure(
                    "action projection lock poisoned".into(),
                )
            })?
            .resolve_action(action_id)
            .ok_or_else(|| spiti_extension_core::ExtensionError::NotFound(action_id.to_string()))?;
        crate::actions::inspect_invoked_action(action, has_selection).map_err(map_plugin_error)
    }

    pub fn preview_action_typed(
        &self,
        prompt: &str,
        path: &str,
        group: &str,
        selection: Option<String>,
        selection_offset: Option<usize>,
        inputs: BTreeMap<String, String>,
    ) -> Result<String, spiti_extension_core::ExtensionError> {
        let ctx = crate::actions::ActionRenderContext {
            path: path.to_string(),
            group: group.to_string(),
            selection: selection.clone(),
            selection_offset,
            invocation_context: Some(spiti_plugin_api::CommandInvocationContext::Editor {
                selection,
                cursor_offset: selection_offset,
            }),
            inputs,
        };
        crate::actions::render_action_prompt(prompt, &ctx).map_err(map_plugin_error)
    }

    pub fn open_session_roster_stream(&self) -> Box<dyn PluginRevisionStream> {
        Box::new(SessionRosterStream {
            rx: self.provider.subscribe_roster(),
        })
    }

    pub fn open_direct_channel_stream(
        &self,
        channel: &str,
        relay: Option<&str>,
    ) -> Result<Box<dyn PluginRevisionStream>, spiti_extension_core::ExtensionError> {
        let relay = relay.map(str::trim).filter(|s| !s.is_empty());
        self.provider
            .open_direct_channel_stream(channel, relay)
            .map_err(map_plugin_error)
    }

    pub fn invoke_direct_channel_typed(
        &self,
        action_id: &str,
        params_json: &str,
    ) -> Result<spiti_plugin_api::ProviderActionResult, spiti_extension_core::ExtensionError> {
        self.provider
            .invoke_direct_channel(action_id, params_json)
            .map_err(map_plugin_error)
    }

    pub fn edit_mount_filters_json(
        &self,
        params_json: &str,
    ) -> Result<Vec<u8>, spiti_extension_core::ExtensionError> {
        crate::mount_filters::edit_mount_filters(params_json).map_err(map_plugin_error)
    }
}

static MOSAICO_PROPERTY_DESCRIPTORS: &[spiti_extension_core::SidecarPropertyDescriptor] = &[
    spiti_extension_core::SidecarPropertyDescriptor {
        key: MOSAICO_ENABLED_PROP,
        label: "Mosaico",
        property_type: spiti_extension_core::PropertyType::Boolean,
        live_only: false,
    },
    spiti_extension_core::SidecarPropertyDescriptor {
        key: MOSAICO_AGENT_PROP,
        label: "Mosaico Agent",
        property_type: spiti_extension_core::PropertyType::Text,
        live_only: false,
    },
    spiti_extension_core::SidecarPropertyDescriptor {
        key: "mosaico:unanswered-questions",
        label: "Unanswered Questions",
        property_type: spiti_extension_core::PropertyType::Boolean,
        live_only: true,
    },
];

impl spiti_extension_core::SidecarPropertyExtractor for MosaicoPlugin {
    fn module_id(&self) -> &'static str {
        "mosaico"
    }

    fn property_descriptors(&self) -> &'static [spiti_extension_core::SidecarPropertyDescriptor] {
        MOSAICO_PROPERTY_DESCRIPTORS
    }

    fn extract_properties(
        &self,
        sidecar: &spiti_extension_core::SidecarSnapshot,
    ) -> Vec<(String, String)> {
        let entries: Vec<PluginNoteEntry> = sidecar
            .entries
            .iter()
            .map(|e| PluginNoteEntry {
                key: e.key.clone(),
                value_json: e.value_json.clone(),
            })
            .collect();
        self.extract_note_properties(&entries)
    }

    fn set_property(
        &self,
        store: &mut dyn spiti_extension_core::NoteSidecarStore,
        key: &str,
        value: Option<&str>,
    ) -> Result<(), spiti_extension_core::ExtensionError> {
        let normalized = key.trim().to_ascii_lowercase();
        match normalized.as_str() {
            MOSAICO_ENABLED_PROP => {
                let enabled = match value {
                    None => false,
                    Some(raw) => match raw.trim().to_ascii_lowercase().as_str() {
                        "" | "false" | "0" | "no" => false,
                        "true" | "1" | "yes" => true,
                        other => {
                            return Err(spiti_extension_core::ExtensionError::InvalidInput(
                                format!(
                                    "invalid boolean value `{other}` for `{MOSAICO_ENABLED_PROP}`"
                                ),
                            ));
                        }
                    },
                };
                if enabled {
                    store.upsert("mosaico", MOSAICO_ENABLED_ENTRY_KEY, "true")?;
                } else {
                    store.delete("mosaico", MOSAICO_ENABLED_ENTRY_KEY)?;
                }
                Ok(())
            }
            MOSAICO_AGENT_PROP => {
                let handle = match value {
                    None => None,
                    Some(raw) => normalize_agent_handle(raw).map_err(map_plugin_error)?,
                };
                if let Some(handle) = handle {
                    let encoded = serde_json::to_string(&handle).map_err(|e| {
                        spiti_extension_core::ExtensionError::ProviderFailure(e.to_string())
                    })?;
                    store.upsert("mosaico", MOSAICO_AGENT_ENTRY_KEY, &encoded)?;
                } else {
                    store.delete("mosaico", MOSAICO_AGENT_ENTRY_KEY)?;
                }
                Ok(())
            }
            other => Err(spiti_extension_core::ExtensionError::NotFound(format!(
                "unsupported Mosaico property: {other}"
            ))),
        }
    }
}

impl spiti_extension_core::VirtualMountProvider for MosaicoPlugin {
    fn module_id(&self) -> &'static str {
        "mosaico"
    }

    fn list_children(
        &self,
        ctx: &spiti_extension_core::MountContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<spiti_extension_core::VirtualPage, spiti_extension_core::ExtensionError> {
        let options = JsonObject::from_json_str(&ctx.options_json).map_err(map_plugin_error)?;
        let provider_ctx = spiti_plugin_api::ProviderContext {
            group_id: ctx.group_id.clone(),
            mount_id: ctx.mount_id.clone(),
            options,
        };
        let page = self
            .provider
            .list_children(&provider_ctx, rel_path, cursor, limit)
            .map_err(map_plugin_error)?;
        Ok(spiti_extension_core::VirtualPage {
            nodes: page
                .nodes
                .into_iter()
                .map(|node| spiti_extension_core::VirtualNode {
                    rel_path: node.rel_path,
                    title: node.title,
                    resource_kind: node.resource_kind,
                    is_container: node.is_container,
                    icon: node.icon,
                    badge_text: node.badge_text,
                    status_tone: node.status_tone.map(|t| match t {
                        spiti_plugin_api::StatusTone::Neutral => {
                            spiti_extension_core::StatusTone::Neutral
                        }
                        spiti_plugin_api::StatusTone::Active => {
                            spiti_extension_core::StatusTone::Active
                        }
                        spiti_plugin_api::StatusTone::Warning => {
                            spiti_extension_core::StatusTone::Warning
                        }
                        spiti_plugin_api::StatusTone::Error => {
                            spiti_extension_core::StatusTone::Error
                        }
                    }),
                })
                .collect(),
            next_cursor: page.next_cursor,
            stale: false,
        })
    }

    fn stat(
        &self,
        ctx: &spiti_extension_core::MountContext,
        rel_path: &str,
    ) -> Result<spiti_extension_core::VirtualNode, spiti_extension_core::ExtensionError> {
        let options = JsonObject::from_json_str(&ctx.options_json).map_err(map_plugin_error)?;
        let provider_ctx = spiti_plugin_api::ProviderContext {
            group_id: ctx.group_id.clone(),
            mount_id: ctx.mount_id.clone(),
            options,
        };
        let node = self
            .provider
            .stat(&provider_ctx, rel_path)
            .map_err(map_plugin_error)?;
        Ok(spiti_extension_core::VirtualNode {
            rel_path: node.rel_path,
            title: node.title,
            resource_kind: node.resource_kind,
            is_container: node.is_container,
            icon: node.icon,
            badge_text: node.badge_text,
            status_tone: node.status_tone.map(|t| match t {
                spiti_plugin_api::StatusTone::Neutral => spiti_extension_core::StatusTone::Neutral,
                spiti_plugin_api::StatusTone::Active => spiti_extension_core::StatusTone::Active,
                spiti_plugin_api::StatusTone::Warning => spiti_extension_core::StatusTone::Warning,
                spiti_plugin_api::StatusTone::Error => spiti_extension_core::StatusTone::Error,
            }),
        })
    }
}

impl spiti_extension_core::HeadlessCommandHandler for MosaicoPlugin {
    fn descriptors(&self) -> Vec<spiti_extension_core::CommandDescriptor> {
        self.note_action_descriptors()
            .into_iter()
            .map(|desc| spiti_extension_core::CommandDescriptor {
                id: format!("plugin.mosaico.{}", desc.action_id),
                title: desc.title,
                description: desc.description,
                scope: match desc.scope {
                    CommandScope::App => spiti_extension_core::CommandScope::App,
                    CommandScope::Window => spiti_extension_core::CommandScope::Window,
                    CommandScope::Path => spiti_extension_core::CommandScope::Path,
                },
                execution_mode: match desc.execution_mode {
                    CommandExecutionMode::Headless => {
                        spiti_extension_core::CommandExecutionMode::Headless
                    }
                    CommandExecutionMode::Ui => spiti_extension_core::CommandExecutionMode::Ui,
                },
                input_schema: desc.input_schema,
                produces_output: desc.produces_output,
                output_fields: desc
                    .output_fields
                    .into_iter()
                    .map(|field| spiti_extension_core::CommandOutputField {
                        id: field.id,
                        label: field.label,
                        semantic_type: field.semantic_type,
                        may_be_missing: field.may_be_missing,
                    })
                    .collect(),
            })
            .collect()
    }

    fn execute(
        &self,
        command_id: &str,
        ctx: &spiti_extension_core::HeadlessCommandContext,
        store: Option<&mut dyn spiti_extension_core::NoteSidecarStore>,
        args: &BTreeMap<String, spiti_extension_core::CommandValue>,
    ) -> Result<spiti_extension_core::CommandValue, spiti_extension_core::ExtensionError> {
        let action_id = command_id
            .strip_prefix("plugin.mosaico.")
            .or_else(|| command_id.strip_prefix("mosaico."))
            .unwrap_or(command_id);
        if action_id == "set_property" {
            let store = store.ok_or_else(|| {
                spiti_extension_core::ExtensionError::InvalidInput(
                    "set_property requires a note sidecar store".into(),
                )
            })?;
            let key = args
                .get("key")
                .and_then(spiti_extension_core::CommandValue::as_str)
                .ok_or_else(|| {
                    spiti_extension_core::ExtensionError::InvalidInput(
                        "missing required `key` argument".into(),
                    )
                })?;
            let val = args
                .get("value")
                .and_then(spiti_extension_core::CommandValue::as_str);
            <Self as spiti_extension_core::SidecarPropertyExtractor>::set_property(
                self, store, key, val,
            )?;
            return Ok(spiti_extension_core::CommandValue::Object(BTreeMap::new()));
        }
        let group_settings = ctx
            .group_settings
            .get("mosaico")
            .and_then(|raw| JsonObject::from_json_str(raw).ok());
        let note_ctx = PluginNoteActionContext {
            group_id: ctx.group_id.clone(),
            logical_path: ctx.logical_path.clone().unwrap_or_default(),
            author: ctx.author.clone(),
            role: ctx.role.clone(),
            group_settings,
            invocation_context: None,
        };
        let payload = serde_json::to_value(args)
            .map_err(|e| spiti_extension_core::ExtensionError::InvalidInput(e.to_string()))?;
        let noop_store = NoopNoteStore;
        let result = self
            .invoke_note_action(&note_ctx, &noop_store, action_id, &payload)
            .map_err(map_plugin_error)?;
        serde_json::from_value(result)
            .map_err(|e| spiti_extension_core::ExtensionError::ProviderFailure(e.to_string()))
    }
}

struct NoopNoteStore;

impl PluginNoteStore for NoopNoteStore {
    fn note_logical_path(&self) -> &str {
        ""
    }
    fn read_entries(&self, _plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError> {
        Ok(Vec::new())
    }
    fn read_entry(&self, _plugin_id: &str, _key: &str) -> Result<Option<String>, PluginError> {
        Ok(None)
    }
    fn upsert_entries(
        &self,
        _plugin_id: &str,
        _entries: &[PluginNoteEntry],
    ) -> Result<(), PluginError> {
        Err(PluginError::InvalidAction(
            "sidecar store unavailable".into(),
        ))
    }
    fn delete_entry(&self, _plugin_id: &str, _key: &str) -> Result<bool, PluginError> {
        Err(PluginError::InvalidAction(
            "sidecar store unavailable".into(),
        ))
    }
    fn create_text_anchor(
        &self,
        _utf16_start: u32,
        _utf16_end: u32,
    ) -> Result<spiti_plugin_api::TextAnchor, PluginError> {
        Err(PluginError::InvalidAction(
            "sidecar store unavailable".into(),
        ))
    }
    fn resolve_text_anchors(
        &self,
        _anchors: &[spiti_plugin_api::TextAnchor],
    ) -> Result<Vec<spiti_plugin_api::ResolvedTextAnchor>, PluginError> {
        Err(PluginError::InvalidAction(
            "sidecar store unavailable".into(),
        ))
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
        fn upsert_entries(
            &self,
            plugin_id: &str,
            entries: &[PluginNoteEntry],
        ) -> Result<(), PluginError> {
            self.entries.lock().unwrap().extend(
                entries
                    .iter()
                    .cloned()
                    .map(|entry| ((plugin_id.to_owned(), entry.key), entry.value_json)),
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
            group_settings: None,
            invocation_context: None,
        }
    }

    #[test]
    fn mosaico_owned_properties_roundtrip_and_clear() {
        let plugin = MosaicoPlugin::new();
        let store = MemNoteStore::new();
        let ctx = test_ctx();

        plugin
            .invoke_note_action(
                &ctx,
                &store,
                "set_enabled",
                &serde_json::json!({"enabled": true}),
            )
            .unwrap();
        plugin
            .invoke_note_action(
                &ctx,
                &store,
                "set_agent",
                &serde_json::json!({"agent": "@Vale-700-Agy"}),
            )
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
                &serde_json::json!({"key": "mosaico", "value": false}),
            )
            .unwrap();
        plugin
            .invoke_note_action(
                &ctx,
                &store,
                "set_property",
                &serde_json::json!({"key": "mosaico-agent", "value": null}),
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
            .invoke_note_action(
                &ctx,
                &store,
                "set_agent",
                &serde_json::json!({"agent": "bad handle!"}),
            )
            .unwrap_err();
        assert!(matches!(err, PluginError::InvalidAction(_)));
    }
}
