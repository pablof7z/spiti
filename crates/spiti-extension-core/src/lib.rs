//! Pure-Rust extension trait & value-type core for Spiti+ first-party modules.
//!
//! Intentionally zero UniFFI, zero Loro, and zero SQLite dependencies so feature
//! crates (`spiti-plugin-pad`, `spiti-plugin-mosaico`, etc.) stay acyclic and
//! fast to test while `notes-peer` remains the sole UniFFI boundary.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Typed error returned by compiled extension traits.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ExtensionError {
    #[error("not found: {0}")]
    NotFound(String),
    #[error("invalid config: {0}")]
    InvalidConfig(String),
    #[error("invalid input: {0}")]
    InvalidInput(String),
    #[error("capability denied: {0}")]
    CapabilityDenied(String),
    #[error("provider failure: {0}")]
    ProviderFailure(String),
}

// MARK: - Sidecar Properties & Anchors

/// Semantic kind of a module-owned note property stored in a note's sidecar room.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PropertyType {
    Text,
    Boolean,
}

/// Static declaration of a note property owned by a compiled extension module.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SidecarPropertyDescriptor {
    pub key: &'static str,
    pub label: &'static str,
    pub property_type: PropertyType,
    pub live_only: bool,
}

/// One key/value entry inside a module's namespace in a note's `plugin/<note_uuid>` sidecar room.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SidecarEntry {
    pub key: String,
    pub value_json: String,
}

/// Immutable snapshot of a note's sidecar entries (and optional text metadata) for property extraction.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SidecarSnapshot {
    pub entries: Vec<SidecarEntry>,
    pub note_text: Option<String>,
    pub text_revision: Option<Vec<u8>>,
}

impl SidecarSnapshot {
    pub fn new(entries: Vec<SidecarEntry>) -> Self {
        Self {
            entries,
            note_text: None,
            text_revision: None,
        }
    }

    pub fn get(&self, key: &str) -> Option<&str> {
        self.entries
            .iter()
            .find(|entry| entry.key == key)
            .map(|entry| entry.value_json.as_str())
    }
}

/// Persistent CRDT text anchor with fuzzy-match context.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextAnchor {
    pub start_cursor: Vec<u8>,
    pub end_cursor: Vec<u8>,
    pub exact: String,
    pub prefix: String,
    pub suffix: String,
    pub hint_utf16_start: u32,
}

/// Resolution fidelity for a [`TextAnchor`] against a note body.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AnchorStatus {
    Exact,
    Fuzzy,
    Orphaned,
}

/// Resolved UTF-16 range for a [`TextAnchor`] in the current note body.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResolvedTextAnchor {
    pub status: AnchorStatus,
    pub utf16_start: Option<u32>,
    pub utf16_end: Option<u32>,
    pub exact: String,
}

/// Per-note sidecar storage and anchor operations implemented by `notes-peer`.
pub trait NoteSidecarStore: Send {
    fn get(&self, module_id: &str, key: &str) -> Result<Option<String>, ExtensionError>;
    fn list(&self, module_id: &str) -> Result<Vec<SidecarEntry>, ExtensionError>;
    fn upsert(
        &mut self,
        module_id: &str,
        key: &str,
        value_json: &str,
    ) -> Result<(), ExtensionError>;
    fn delete(&mut self, module_id: &str, key: &str) -> Result<(), ExtensionError>;
    fn note_text(&self) -> Result<String, ExtensionError>;
    fn create_anchor(&self, utf16_start: u32, utf16_end: u32)
    -> Result<TextAnchor, ExtensionError>;
    fn resolve_anchor(&self, anchor: &TextAnchor) -> Result<ResolvedTextAnchor, ExtensionError>;
}

/// Extracts and mutates module-owned note properties backed by a note's sidecar room.
pub trait SidecarPropertyExtractor: Send + Sync {
    fn module_id(&self) -> &'static str;
    fn property_descriptors(&self) -> &'static [SidecarPropertyDescriptor];
    fn extract_properties(&self, sidecar: &SidecarSnapshot) -> Vec<(String, String)>;
    fn set_property(
        &self,
        store: &mut dyn NoteSidecarStore,
        key: &str,
        value: Option<&str>,
    ) -> Result<(), ExtensionError>;
}

// MARK: - Headless Commands

/// Target scope of a command in the unified Spiti+ command registry.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CommandScope {
    App,
    Window,
    Path,
}

/// Execution mode declaring whether a command can run headlessly or requires UI.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CommandExecutionMode {
    Headless,
    Ui,
}

/// Named output field exposed by a command for pipeline composition.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandOutputField {
    pub id: String,
    pub label: String,
    pub semantic_type: String,
    pub may_be_missing: bool,
}

/// Declarative descriptor for a headless command exposed by a module.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandDescriptor {
    pub id: String,
    pub title: String,
    pub description: String,
    pub scope: CommandScope,
    pub execution_mode: CommandExecutionMode,
    pub input_schema: serde_json::Value,
    pub produces_output: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub output_fields: Vec<CommandOutputField>,
}

/// Typed value passed into or returned from a headless command.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum CommandValue {
    Null,
    Bool(bool),
    Int(i64),
    Uint(u64),
    Float(f64),
    String(String),
    Array(Vec<CommandValue>),
    Object(BTreeMap<String, CommandValue>),
}

impl CommandValue {
    pub fn as_str(&self) -> Option<&str> {
        match self {
            Self::String(s) => Some(s.as_str()),
            _ => None,
        }
    }

    pub fn as_u64(&self) -> Option<u64> {
        match self {
            Self::Uint(n) => Some(*n),
            Self::Int(n) if *n >= 0 => Some(*n as u64),
            _ => None,
        }
    }

    pub fn as_object(&self) -> Option<&BTreeMap<String, CommandValue>> {
        match self {
            Self::Object(map) => Some(map),
            _ => None,
        }
    }
}

/// Optional invocation metadata captured when a command runs from a hook or pipeline.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct CommandInvocationContext {
    pub source: Option<String>,
    pub metadata: BTreeMap<String, CommandValue>,
}

/// Execution context passed into [`HeadlessCommandHandler::execute`].
#[derive(Debug, Clone, Default, PartialEq)]
pub struct HeadlessCommandContext {
    pub group_id: String,
    pub logical_path: Option<String>,
    pub author: String,
    pub role: String,
    pub group_settings: BTreeMap<String, String>,
    pub invocation_context: Option<CommandInvocationContext>,
}

/// Executes headless commands contributed by a compiled Rust module (CLI, daemon, hooks).
pub trait HeadlessCommandHandler: Send + Sync {
    fn descriptors(&self) -> Vec<CommandDescriptor>;
    fn execute(
        &self,
        command_id: &str,
        ctx: &HeadlessCommandContext,
        store: Option<&mut dyn NoteSidecarStore>,
        args: &BTreeMap<String, CommandValue>,
    ) -> Result<CommandValue, ExtensionError>;
}

// MARK: - Virtual Mounts

/// Semantic visual tone for badges or status indicators on virtual nodes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StatusTone {
    Neutral,
    Active,
    Warning,
    Error,
}

/// Execution context passed into [`VirtualMountProvider`] calls.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MountContext {
    pub group_id: String,
    pub mount_id: String,
    pub options_json: String,
}

/// Mount-relative node returned by [`VirtualMountProvider::list_children`] and `stat`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VirtualNode {
    pub rel_path: String,
    pub title: String,
    pub resource_kind: String,
    pub is_container: bool,
    pub icon: Option<String>,
    pub badge_text: Option<String>,
    pub status_tone: Option<StatusTone>,
}

/// Bounded page of virtual children returned by [`VirtualMountProvider::list_children`].
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct VirtualPage {
    pub nodes: Vec<VirtualNode>,
    pub next_cursor: Option<String>,
    pub stale: bool,
}

/// Mount-relative tree provider for virtual folders/resources inside `NamespaceRouter`.
pub trait VirtualMountProvider: Send + Sync {
    fn module_id(&self) -> &'static str;
    fn list_children(
        &self,
        ctx: &MountContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, ExtensionError>;
    fn stat(&self, ctx: &MountContext, rel_path: &str) -> Result<VirtualNode, ExtensionError>;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sidecar_snapshot_looks_up_entries() {
        let snap = SidecarSnapshot::new(vec![SidecarEntry {
            key: "agent".into(),
            value_json: "\"builder\"".into(),
        }]);
        assert_eq!(snap.get("agent"), Some("\"builder\""));
        assert_eq!(snap.get("missing"), None);
    }

    #[test]
    fn command_value_helpers() {
        let mut obj = BTreeMap::new();
        obj.insert("path".into(), CommandValue::String("/notes/a".into()));
        obj.insert("offset".into(), CommandValue::Int(42));
        let val = CommandValue::Object(obj);
        let map = val.as_object().expect("object");
        assert_eq!(
            map.get("path").and_then(CommandValue::as_str),
            Some("/notes/a")
        );
        assert_eq!(map.get("offset").and_then(CommandValue::as_u64), Some(42));
    }
}
