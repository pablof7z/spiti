//! Pure-Rust extension trait & value-type core for Spiti+ first-party modules.
//!
//! Intentionally zero UniFFI, zero Loro, zero SQLite, and zero tokio dependencies
//! so feature crates (`spiti-plugin-pad`, `spiti-plugin-mosaico`, etc.) stay acyclic
//! and fast to test while `notes-peer` remains the sole UniFFI boundary.

use std::collections::BTreeMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use thiserror::Error;

/// Validated JSON object carried across Rust extension boundaries without string re-parsing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JsonObject(serde_json::Value);

impl JsonObject {
    pub fn empty() -> Self {
        Self(serde_json::Value::Object(serde_json::Map::new()))
    }

    pub fn from_map(map: serde_json::Map<String, serde_json::Value>) -> Self {
        Self(serde_json::Value::Object(map))
    }

    pub fn from_value(value: serde_json::Value) -> Result<Self, ExtensionError> {
        if value.is_object() {
            Ok(Self(value))
        } else {
            Err(ExtensionError::InvalidConfig(
                "expected a JSON object".to_string(),
            ))
        }
    }

    pub fn from_json_str(raw: &str) -> Result<Self, ExtensionError> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return Ok(Self::empty());
        }
        let value: serde_json::Value = serde_json::from_str(trimmed)
            .map_err(|e| ExtensionError::InvalidConfig(format!("invalid JSON object: {e}")))?;
        Self::from_value(value)
    }

    pub fn as_value(&self) -> &serde_json::Value {
        &self.0
    }

    pub fn into_value(self) -> serde_json::Value {
        self.0
    }

    pub fn as_map(&self) -> &serde_json::Map<String, serde_json::Value> {
        self.0
            .as_object()
            .expect("JsonObject invariant: inner value is always Value::Object")
    }

    pub fn deserialize<T: DeserializeOwned>(&self) -> Result<T, serde_json::Error> {
        T::deserialize(&self.0)
    }

    pub fn to_json_string(&self) -> Result<String, serde_json::Error> {
        serde_json::to_string(&self.0)
    }
}

impl Default for JsonObject {
    fn default() -> Self {
        Self::empty()
    }
}

impl Serialize for JsonObject {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.0.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for JsonObject {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let map = serde_json::Map::<String, serde_json::Value>::deserialize(deserializer)?;
        Ok(Self::from_map(map))
    }
}

/// Typed error returned by compiled extension modules and host extension dispatch.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ExtensionError {
    #[error("not found: {0}")]
    NotFound(String),
    #[error("capability denied: {0}")]
    CapabilityDenied(String),
    #[error("invalid config: {0}")]
    InvalidConfig(String),
    #[error("invalid input: {0}")]
    InvalidInput(String),
    #[error("invalid action: {0}")]
    InvalidAction(String),
    #[error("provider failure: {0}")]
    ProviderFailure(String),
}

// MARK: - Module Metadata & Capabilities

/// Capabilities declared by a compiled extension module.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ExtensionCapabilities {
    pub provides_paths: bool,
    pub supports_write_back: bool,
    pub provides_hooks: bool,
    #[serde(default)]
    pub provides_note_actions: bool,
}

/// Static metadata describing a compiled Rust extension module.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExtensionDescriptor {
    pub id: &'static str,
    pub display_name: &'static str,
    pub capabilities: ExtensionCapabilities,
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
    #[serde(default)]
    pub live_only: bool,
}

/// One key/value entry inside a module's namespace in a note's `plugin/<note_uuid>` sidecar room.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SidecarEntry {
    pub key: String,
    pub value_json: String,
}

/// Changes to entries in one module namespace, prepared against a note snapshot.
#[derive(Debug, Default)]
pub struct NoteSidecarPatch {
    pub upserts: Vec<SidecarEntry>,
    pub deletes: Vec<String>,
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
pub enum ResolvedAnchorStatus {
    Resolved,
    Fallback,
    Orphaned,
}

/// Resolved UTF-16 range for a [`TextAnchor`] in the current note body.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResolvedTextAnchor {
    pub status: ResolvedAnchorStatus,
    pub utf16_start: Option<u32>,
    pub utf16_end: Option<u32>,
    pub exact: String,
}

/// Read-only note state used to prepare a conditional sidecar mutation.
pub trait NoteSidecarSnapshot {
    fn document_id(&self) -> Option<String> {
        None
    }

    fn markdown(&self) -> Option<String> {
        None
    }

    fn text_revision(&self) -> Option<&[u8]> {
        None
    }

    fn entries(&self) -> &[SidecarEntry];

    fn create_text_anchor(&self, start: u32, end: u32) -> Result<TextAnchor, ExtensionError>;

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, ExtensionError>;
}

pub type PrepareNotePatch<'a> = dyn Fn(&dyn NoteSidecarSnapshot) -> Result<(NoteSidecarPatch, serde_json::Value), ExtensionError>
    + 'a;

/// Narrow, Loro-free storage and text-anchor interface for per-note module state.
///
/// Implemented by `notes-peer` over a sibling `plugin/<note_uuid>` CRDT room so
/// compiled modules never depend on `LoroDoc`, `LocalNotes`, or `LogicalPath`.
pub trait NoteSidecarStore: Send + Sync {
    fn note_logical_path(&self) -> &str;

    fn read_entries(&self, module_id: &str) -> Result<Vec<SidecarEntry>, ExtensionError>;

    fn read_entry(&self, module_id: &str, key: &str) -> Result<Option<String>, ExtensionError>;

    fn upsert_entry(
        &self,
        module_id: &str,
        key: &str,
        value_json: &str,
    ) -> Result<(), ExtensionError> {
        self.upsert_entries(
            module_id,
            &[SidecarEntry {
                key: key.to_owned(),
                value_json: value_json.to_owned(),
            }],
        )
    }

    /// Persists all entries in one checkpoint, or leaves the sidecar unchanged.
    fn upsert_entries(
        &self,
        module_id: &str,
        entries: &[SidecarEntry],
    ) -> Result<(), ExtensionError>;

    /// Revalidates the snapshot before accepting a patch or a validation error.
    /// The preparer can run again and must have no externally visible effects.
    fn apply_conditional_patch(
        &self,
        _module_id: &str,
        _prepare: &PrepareNotePatch<'_>,
    ) -> Result<serde_json::Value, ExtensionError> {
        Err(ExtensionError::CapabilityDenied(
            "conditional note writes are unavailable".into(),
        ))
    }

    fn delete_entry(&self, module_id: &str, key: &str) -> Result<bool, ExtensionError>;

    fn create_text_anchor(
        &self,
        utf16_start: u32,
        utf16_end: u32,
    ) -> Result<TextAnchor, ExtensionError>;

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, ExtensionError>;
}

// MARK: - Headless Commands & Note Actions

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

/// Declarative metadata for a single local action exposed by a compiled module.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionDescriptor {
    pub action_id: String,
    pub title: String,
    pub description: String,
    pub scope: CommandScope,
    pub execution_mode: CommandExecutionMode,
    pub input_schema: serde_json::Value,
    pub produces_output: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub output_fields: Vec<CommandOutputField>,
}

/// Unified command descriptor returned by live `list-commands` introspection.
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
    pub available: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub unavailable_reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
}

/// Validates a module's local action ID and constructs its canonical `plugin.<module_id>.<action_id>` ID.
pub fn canonical_plugin_command_id(
    module_id: &str,
    action_id: &str,
) -> Result<String, ExtensionError> {
    let module = module_id.trim();
    let action = action_id.trim();
    if module.is_empty()
        || !module
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(ExtensionError::InvalidAction(format!(
            "invalid plugin ID '{module_id}' (expected lowercase [a-z0-9_-]+)"
        )));
    }
    if action.is_empty()
        || action.contains('.')
        || !action
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(ExtensionError::InvalidAction(format!(
            "invalid local action ID '{action_id}' for plugin '{module}' (expected unqualified lowercase [a-z0-9_-]+ without '.')"
        )));
    }
    Ok(format!("plugin.{module}.{action}"))
}

/// Parses a canonical `plugin.<module_id>.<action_id>` command identifier into
/// `(module_id, action_id)`, returning `None` if it is not a valid canonical command ID.
pub fn parse_canonical_plugin_command_id(command_id: &str) -> Option<(&str, &str)> {
    let rest = command_id.trim().strip_prefix("plugin.")?;
    let (module_id, action_id) = rest.split_once('.')?;
    let valid_seg = |s: &str| {
        !s.is_empty()
            && !s.contains('.')
            && s.bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    };
    if valid_seg(module_id) && valid_seg(action_id) {
        Some((module_id, action_id))
    } else {
        None
    }
}

/// Polymorphic ambient invocation context attached to a command execution.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum CommandInvocationContext {
    Editor {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        selection: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        cursor_offset: Option<usize>,
    },
    HookEvent {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        event: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        hook_id: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        group: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        path: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        author: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        added_lines: Option<u32>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        removed_lines: Option<u32>,
        #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
        frontmatter: BTreeMap<String, serde_json::Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        body: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        diff: Option<String>,
    },
}

/// Execution context passed to [`SpitiExtension::invoke_note_action`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NoteActionContext {
    pub group_id: String,
    pub logical_path: String,
    pub author: String,
    pub role: String,
    /// Synced per-group settings for the target module (from `.settings.json`), if configured.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_settings: Option<JsonObject>,
    /// Ambient invocation context (interactive editor selection/cursor or hook event slice).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invocation_context: Option<CommandInvocationContext>,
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
    pub options: JsonObject,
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
}

/// Validates that a provider-returned `rel_path` stays strictly inside its mount.
pub fn validate_rel_path(rel_path: &str) -> Result<&str, ExtensionError> {
    if rel_path.is_empty() {
        return Ok("");
    }
    if rel_path.starts_with('/') || rel_path.ends_with('/') || rel_path.contains('\\') {
        return Err(ExtensionError::InvalidAction(format!(
            "rel_path must be mount-relative without leading/trailing slash: {rel_path}"
        )));
    }
    for segment in rel_path.split('/') {
        if segment.is_empty() || segment == "." || segment == ".." {
            return Err(ExtensionError::InvalidAction(format!(
                "rel_path contains illegal segment: {rel_path}"
            )));
        }
    }
    Ok(rel_path)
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

    /// Applies a mount editor draft to the current mount options.
    fn patch_mount_options(
        &self,
        _original: &JsonObject,
        _current: &JsonObject,
        _edits_json: &str,
    ) -> Result<JsonObject, ExtensionError> {
        Err(ExtensionError::NotFound(
            "patch_mount_options not supported".into(),
        ))
    }
}

// MARK: - Typed Revision Stream

/// Zero-`tokio` asynchronous revision stream returned by compiled module streams.
pub trait RevisionStream: Send {
    fn initial_revision(&mut self) -> Result<Option<u64>, ExtensionError>;

    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, ExtensionError>> + Send + 'a>>;
}

// MARK: - Root Extension Trait

/// Root trait implemented by compiled Rust extension modules (`PadPlugin`, `MosaicoPlugin`).
///
/// Intentionally contains zero JSON-RPC query/stream/action methods: UI clients call typed
/// UniFFI objects (`PadStore`, `MosaicoClient`) directly.
pub trait SpitiExtension: Send + Sync {
    fn descriptor(&self) -> ExtensionDescriptor;

    fn virtual_mount_provider(&self) -> Option<Arc<dyn VirtualMountProvider>> {
        None
    }

    /// Notifies a compiled module whenever synced root settings for it hydrate or change.
    fn on_settings_changed(&self, _revision: u64, _settings: Option<&JsonObject>) {}

    /// Declares note properties owned by this module (stored in `plugin/<note_uuid>`).
    fn owned_property_descriptors(&self) -> Vec<SidecarPropertyDescriptor> {
        Vec::new()
    }

    /// Deterministically projects this module's per-note CRDT entries into canonical
    /// `(property_key, string_value)` pairs for search, View evaluation, and Inspector display.
    fn extract_note_properties(&self, _entries: &[SidecarEntry]) -> Vec<(String, String)> {
        Vec::new()
    }

    /// Publishes committed actions through the workspace sidecar journal.
    fn uses_note_action_journal(&self) -> bool {
        false
    }

    /// Declares the headless note-scoped actions this module supports for live command discovery.
    fn note_action_descriptors(&self) -> Vec<ActionDescriptor> {
        Vec::new()
    }

    /// Executes a headless note-scoped action against a note's [`NoteSidecarStore`].
    fn invoke_note_action(
        &self,
        _ctx: &NoteActionContext,
        _store: &dyn NoteSidecarStore,
        action_id: &str,
        _payload: &serde_json::Value,
    ) -> Result<serde_json::Value, ExtensionError> {
        Err(ExtensionError::NotFound(format!(
            "unsupported note action: {action_id}"
        )))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_rel_path_rejects_traversal_and_absolute_paths() {
        assert_eq!(validate_rel_path("").unwrap(), "");
        assert_eq!(
            validate_rel_path("channels/household").unwrap(),
            "channels/household"
        );
        assert!(validate_rel_path("/abs").is_err());
        assert!(validate_rel_path("../escape").is_err());
        assert!(validate_rel_path("a/../b").is_err());
        assert!(validate_rel_path("a//b").is_err());
        assert!(validate_rel_path("a/").is_err());
    }

    #[test]
    fn parse_canonical_plugin_command_id_handles_valid_and_invalid_ids() {
        assert_eq!(
            parse_canonical_plugin_command_id("plugin.mosaico.send-action"),
            Some(("mosaico", "send-action"))
        );
        assert_eq!(
            parse_canonical_plugin_command_id("plugin.pad.comment"),
            Some(("pad", "comment"))
        );
        assert_eq!(
            parse_canonical_plugin_command_id("workspace.new-note"),
            None
        );
        assert_eq!(
            parse_canonical_plugin_command_id("plugin.mosaico.a.b"),
            None
        );
        assert_eq!(
            parse_canonical_plugin_command_id("plugin.Mosaico.send"),
            None
        );
        assert_eq!(parse_canonical_plugin_command_id("plugin..send"), None);
    }

    #[test]
    fn command_invocation_context_round_trips() {
        let hook_ctx = CommandInvocationContext::HookEvent {
            event: Some("note.updated".into()),
            hook_id: Some("review-hook".into()),
            group: Some("personal".into()),
            path: Some("/projects/spiti/spec".into()),
            author: Some("Pablo".into()),
            added_lines: Some(3),
            removed_lines: Some(1),
            frontmatter: BTreeMap::from([(
                "status".into(),
                serde_json::Value::String("in-progress".into()),
            )]),
            body: None,
            diff: Some("@@ -1,1 +1,2 @@\n+hello".into()),
        };
        let encoded = serde_json::to_string(&hook_ctx).unwrap();
        let decoded: CommandInvocationContext = serde_json::from_str(&encoded).unwrap();
        assert_eq!(decoded, hook_ctx);
    }
}
