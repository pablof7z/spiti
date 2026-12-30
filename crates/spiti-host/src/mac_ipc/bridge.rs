use std::{
    collections::{BTreeMap, BTreeSet, btree_map::Entry},
    sync::{Arc, RwLock},
};

use anyhow::Result;
use notes_peer::spiti_plugin_api::{CommandDescriptor, CommandInvocationContext};
use serde::{Deserialize, Serialize};

use super::control_host::MacHooksError;

/// Foreign async callback implemented by Swift (`WorkspacePool`) to execute
/// Mac UI commands (`list-commands`, `run`) on `@MainActor`.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait MacUiCommandBridge: Send + Sync {
    async fn handle_command_json(&self, request_json: String) -> String;
}

/// Shared, interior-mutable slot holding an optional in-process `MacUiCommandBridge`.
/// Cloned across `MacControlHostServer`, `GroupManager`, and `HookWatcher` so bridge
/// registration works regardless of startup order.
pub type UiCommandBridgeSlot = Arc<RwLock<Option<Arc<dyn MacUiCommandBridge>>>>;

/// Creates an empty `UiCommandBridgeSlot`.
pub fn new_ui_command_bridge_slot() -> UiCommandBridgeSlot {
    Arc::new(RwLock::new(None))
}

/// Typed `params` payload for `{"command":"run","params":{...}}` sent to `MacUiCommandBridge`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacUiRunParams {
    pub id: String,
    pub activate: bool,
    #[serde(default)]
    pub allow_prompt: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_address: Option<uuid::Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local_workspace_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invocation_context: Option<CommandInvocationContext>,
    #[serde(default, skip_serializing_if = "serde_json::Map::is_empty")]
    pub arguments: serde_json::Map<String, serde_json::Value>,
}

/// Typed wire request envelope sent to `MacUiCommandBridge::handle_command_json`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacUiCommandRequest<P> {
    pub command: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub params: Option<P>,
}

/// Typed wire response returned by `MacUiCommandBridge::handle_command_json`.
#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
pub struct MacUiCommandResponse {
    pub ok: bool,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub result: Option<serde_json::Value>,
    #[serde(default)]
    pub commands: Option<Vec<CommandDescriptor>>,
    #[serde(default)]
    pub unavailable: bool,
}

pub const DUPLICATE_COMMAND_OWNER_REASON: &str =
    "This command has multiple registrations across the daemon and Mac app catalogs.";

/// Keep one display entry per ID and remove ambiguous commands from execution.
pub fn merge_command_catalogs(
    commands: impl IntoIterator<Item = CommandDescriptor>,
) -> (Vec<CommandDescriptor>, BTreeSet<String>) {
    let mut by_id = BTreeMap::new();
    let mut collisions = BTreeSet::new();
    for command in commands {
        match by_id.entry(command.id.clone()) {
            Entry::Vacant(entry) => {
                entry.insert(command);
            }
            Entry::Occupied(mut entry) => {
                collisions.insert(command.id);
                let descriptor = entry.get_mut();
                descriptor.available = false;
                descriptor.unavailable_reason = Some(DUPLICATE_COMMAND_OWNER_REASON.to_owned());
            }
        }
    }
    (by_id.into_values().collect(), collisions)
}

/// Apply the same ownership policy in the Mac Hooks settings command picker.
#[uniffi::export]
pub fn merge_command_catalogs_json(commands_json: String) -> Result<String, MacHooksError> {
    let commands = serde_json::from_str::<Vec<CommandDescriptor>>(&commands_json);
    commands
        .and_then(|commands| serde_json::to_string(&merge_command_catalogs(commands).0))
        .map_err(|error| MacHooksError::OperationFailed {
            detail: error.to_string(),
        })
}

pub async fn list_ui_commands(
    bridge: &dyn MacUiCommandBridge,
) -> Result<Vec<CommandDescriptor>, String> {
    let response = bridge
        .handle_command_json(
            r#"{"command":"list-commands","params":{"include_dynamic_parameters":false}}"#.into(),
        )
        .await;
    let response = serde_json::from_str::<MacUiCommandResponse>(&response)
        .map_err(|err| format!("invalid UI command catalog JSON: {err}"))?;
    if !response.ok {
        return Err(response
            .error
            .unwrap_or_else(|| "The Mac app rejected command discovery.".to_owned()));
    }
    response
        .commands
        .ok_or_else(|| "The Mac app returned no command catalog.".to_owned())
}

/// Dispatches a typed `run` command in-process through `MacUiCommandBridge`.
pub async fn dispatch_ui_run_command(
    bridge: &dyn MacUiCommandBridge,
    params: MacUiRunParams,
) -> Result<MacUiCommandResponse, String> {
    let request = MacUiCommandRequest {
        command: "run".to_owned(),
        params: Some(params),
    };
    let request_json = serde_json::to_string(&request)
        .map_err(|err| format!("serialize UI run request: {err}"))?;
    let response_json = bridge.handle_command_json(request_json).await;
    serde_json::from_str::<MacUiCommandResponse>(&response_json)
        .map_err(|err| format!("invalid UI command response JSON: {err}"))
}
