//! Leaf provider-facing plugin API for Spiti+.
//!
//! This crate intentionally has zero dependency on `notes-peer`, `LogicalPath`,
//! `WorkspacePath`, or host routing/config types. Every `PathProvider` speaks
//! strictly in mount-relative `rel_path` strings on both inputs and outputs.

use std::collections::BTreeMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use thiserror::Error;

/// Validated JSON object carried across Rust plugin boundaries without string re-parsing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JsonObject(serde_json::Value);

impl JsonObject {
    pub fn empty() -> Self {
        Self(serde_json::Value::Object(serde_json::Map::new()))
    }

    pub fn from_map(map: serde_json::Map<String, serde_json::Value>) -> Self {
        Self(serde_json::Value::Object(map))
    }

    pub fn from_value(value: serde_json::Value) -> Result<Self, PluginError> {
        if value.is_object() {
            Ok(Self(value))
        } else {
            Err(PluginError::InvalidConfig(
                "expected a JSON object".to_string(),
            ))
        }
    }

    pub fn from_json_str(raw: &str) -> Result<Self, PluginError> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return Ok(Self::empty());
        }
        let value: serde_json::Value = serde_json::from_str(trimmed)
            .map_err(|e| PluginError::InvalidConfig(format!("invalid JSON object: {e}")))?;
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

/// Typed error returned by compiled plugins and host plugin dispatch.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum PluginError {
    #[error("not found: {0}")]
    NotFound(String),
    #[error("capability denied: {0}")]
    CapabilityDenied(String),
    #[error("invalid config: {0}")]
    InvalidConfig(String),
    #[error("invalid action: {0}")]
    InvalidAction(String),
    #[error("provider failure: {0}")]
    ProviderFailure(String),
}

/// Capabilities declared by a compiled plugin and enforced at the host boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct PluginCapabilities {
    pub provides_paths: bool,
    pub supports_write_back: bool,
    pub provides_hooks: bool,
    #[serde(default)]
    pub provides_note_actions: bool,
}

/// Semantic kind of a plugin-owned note property declared by a compiled plugin.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PluginPropertyKind {
    Text,
    Boolean,
}

/// Static declaration of a note property owned by a compiled Rust plugin.
///
/// Declared keys are reserved after lowercase normalization: raw YAML frontmatter
/// cannot shadow them, generic frontmatter editors hide them, and `spiti edit --prop`
/// routes mutations through the owning plugin's `set_property` note action.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginPropertyDescriptor {
    pub key: &'static str,
    pub label: &'static str,
    pub kind: PluginPropertyKind,
    /// The value is supplied by the live client provider, outside the persisted checkpoint.
    #[serde(default)]
    pub live_only: bool,
}

/// Static metadata describing a compiled Rust plugin.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginDescriptor {
    pub id: &'static str,
    pub display_name: &'static str,
    pub capabilities: PluginCapabilities,
}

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

/// Named result field that a command can expose to a later step.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandOutputField {
    pub id: String,
    pub label: String,
    pub semantic_type: String,
    pub may_be_missing: bool,
}

/// Declarative metadata for a single local action exposed by a compiled plugin.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginActionDescriptor {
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

/// Validates a plugin's local action ID and constructs its canonical `plugin.<plugin_id>.<action_id>` ID.
///
/// Rejects empty, uppercase, already-qualified (containing `.`), or invalid characters so plugins
/// cannot accidentally double-prefix their own IDs (e.g. `plugin.pad.pad.comment`).
pub fn canonical_plugin_command_id(
    plugin_id: &str,
    action_id: &str,
) -> Result<String, PluginError> {
    let plugin = plugin_id.trim();
    let action = action_id.trim();
    if plugin.is_empty()
        || !plugin
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(PluginError::InvalidAction(format!(
            "invalid plugin ID '{plugin_id}' (expected lowercase [a-z0-9_-]+)"
        )));
    }
    if action.is_empty()
        || action.contains('.')
        || !action
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(PluginError::InvalidAction(format!(
            "invalid local action ID '{action_id}' for plugin '{plugin}' (expected unqualified lowercase [a-z0-9_-]+ without '.')"
        )));
    }
    Ok(format!("plugin.{plugin}.{action}"))
}

/// Parses a canonical `plugin.<plugin_id>.<action_id>` command identifier into
/// `(plugin_id, action_id)`, returning `None` if it is not a valid canonical plugin command ID.
pub fn parse_canonical_plugin_command_id(command_id: &str) -> Option<(&str, &str)> {
    let rest = command_id.trim().strip_prefix("plugin.")?;
    let (plugin_id, action_id) = rest.split_once('.')?;
    let valid_seg = |s: &str| {
        !s.is_empty()
            && !s.contains('.')
            && s.bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    };
    if valid_seg(plugin_id) && valid_seg(action_id) {
        Some((plugin_id, action_id))
    } else {
        None
    }
}

/// Semantic visual tone for badges or status indicators on virtual nodes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StatusTone {
    Neutral,
    Active,
    Warning,
    Error,
}

/// Per-node capability flags advertised by `PathProvider::read` / `stat`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct NodeCapabilities {
    pub readable: bool,
    pub streamable: bool,
    pub writable: bool,
}

/// Execution context passed by `NamespaceRouter` into every `PathProvider` call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderContext {
    pub group_id: String,
    pub mount_id: String,
    pub options: JsonObject,
}

/// Mount-relative node returned by `PathProvider::list_children` and `stat`.
///
/// `rel_path` MUST be relative to the mount root (no leading `/`, no `..` segments).
/// `NamespaceRouter` validates containment and joins it with the mount prefix.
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

/// Bounded page of virtual children returned by `PathProvider::list_children`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VirtualPage {
    pub nodes: Vec<VirtualNode>,
    pub next_cursor: Option<String>,
}

/// Point-in-time snapshot returned by `PathProvider::read`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ArtifactPayload {
    pub resource_kind: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
    pub cursor: Option<String>,
    pub capabilities: NodeCapabilities,
}

/// Typed write-back request sent via `PathProvider::invoke`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderAction {
    pub action_id: String,
    pub payload_json: String,
}

/// Result of `PathProvider::invoke`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderActionResult {
    pub message: Option<String>,
    pub updated_payload: Option<ArtifactPayload>,
}

/// Mount-relative virtual path provider implemented by compiled Rust plugins.
///
/// All methods are invoked strictly outside `LocalNotes.store` mutexes.
pub trait PathProvider: Send + Sync {
    fn provider_id(&self) -> &'static str;

    fn list_children(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError>;

    fn stat(&self, ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError>;

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError>;

    fn open_stream(
        &self,
        _ctx: &ProviderContext,
        rel_path: &str,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported virtual stream: {rel_path}"
        )))
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError>;
}

/// Context passed to compiled `PluginHookSubscriber`s when a Loro note changes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PluginHookContext {
    pub group_id: String,
    pub event: String,
    pub logical_path: String,
    pub properties: BTreeMap<String, serde_json::Value>,
    pub is_local_edit: bool,
    pub is_agent_edit: bool,
}

/// Compiled background hook subscriber invoked by `spiti daemon` for enabled groups.
pub trait PluginHookSubscriber: Send + Sync {
    fn subscriber_id(&self) -> &'static str;

    fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError>;
}

/// Stable CRDT text anchor (point or range) into a note's Markdown content.
///
/// Stores opaque Loro cursor bytes (encoded at the `notes-peer` boundary) plus
/// a `TextQuoteSelector` fallback (`exact`, `prefix`, `suffix`, `hint_utf16_start`)
/// so anchors survive both concurrent character edits and full-text replacements.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextAnchor {
    pub start_cursor: Vec<u8>,
    pub end_cursor: Vec<u8>,
    pub exact: String,
    pub prefix: String,
    pub suffix: String,
    pub hint_utf16_start: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResolvedAnchorStatus {
    Resolved,
    Fallback,
    Orphaned,
}

/// Live UTF-16 resolution of a `TextAnchor` against the current note text.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResolvedTextAnchor {
    pub status: ResolvedAnchorStatus,
    pub utf16_start: Option<u32>,
    pub utf16_end: Option<u32>,
    pub exact: String,
}

/// Single key/value JSON entry stored in a note's per-plugin sidecar CRDT map.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginNoteEntry {
    pub key: String,
    pub value_json: String,
}

/// Changes to entries in one plugin namespace, prepared against a note snapshot.
#[derive(Debug, Default)]
pub struct PluginNotePatch {
    pub upserts: Vec<PluginNoteEntry>,
    pub deletes: Vec<String>,
}

/// Read-only note state used to prepare a conditional mutation.
pub trait PluginNoteSnapshot {
    /// Identity of the admitted document, independent of its route.
    fn document_id(&self) -> Option<String> {
        None
    }

    /// The persisted Markdown used by this snapshot's UTF-16 offsets.
    fn markdown(&self) -> Option<String> {
        None
    }

    /// Opaque version of the persisted text and its CRDT coordinates.
    fn text_revision(&self) -> Option<&[u8]> {
        None
    }

    fn entries(&self) -> &[PluginNoteEntry];

    fn create_text_anchor(&self, start: u32, end: u32) -> Result<TextAnchor, PluginError>;

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, PluginError>;
}

pub type PrepareNotePatch<'a> = dyn Fn(&dyn PluginNoteSnapshot) -> Result<(PluginNotePatch, serde_json::Value), PluginError>
    + 'a;

/// Narrow, Loro-free storage and text-anchor interface for per-note plugin state.
///
/// Implemented by `notes-peer` over a sibling `plugin/<note_uuid>` CRDT room so
/// compiled plugins never depend on `LoroDoc`, `LocalNotes`, or `LogicalPath`.
pub trait PluginNoteStore: Send + Sync {
    fn note_logical_path(&self) -> &str;

    fn read_entries(&self, plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError>;

    fn read_entry(&self, plugin_id: &str, key: &str) -> Result<Option<String>, PluginError>;

    fn upsert_entry(
        &self,
        plugin_id: &str,
        key: &str,
        value_json: &str,
    ) -> Result<(), PluginError> {
        self.upsert_entries(
            plugin_id,
            &[PluginNoteEntry {
                key: key.to_owned(),
                value_json: value_json.to_owned(),
            }],
        )
    }

    /// Persists all entries in one checkpoint, or leaves the sidecar unchanged.
    fn upsert_entries(
        &self,
        plugin_id: &str,
        entries: &[PluginNoteEntry],
    ) -> Result<(), PluginError>;

    /// Revalidates the snapshot before accepting a patch or a validation error.
    /// The preparer can run again and must have no externally visible effects.
    fn apply_conditional_patch(
        &self,
        _plugin_id: &str,
        _prepare: &PrepareNotePatch<'_>,
    ) -> Result<serde_json::Value, PluginError> {
        Err(PluginError::CapabilityDenied(
            "conditional note writes are unavailable".into(),
        ))
    }

    fn delete_entry(&self, plugin_id: &str, key: &str) -> Result<bool, PluginError>;

    fn create_text_anchor(
        &self,
        utf16_start: u32,
        utf16_end: u32,
    ) -> Result<TextAnchor, PluginError>;

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, PluginError>;
}

/// Polymorphic ambient invocation context attached to a command execution.
///
/// Interactive omnibar/palette calls supply `Editor` context (selection, cursor);
/// automated `spiti-host` hooks supply `HookEvent` context containing only the
/// event fields the hook opted to send.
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

/// Execution context passed to `SpitiRustPlugin::invoke_note_action`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginNoteActionContext {
    pub group_id: String,
    pub logical_path: String,
    pub author: String,
    pub role: String,
    /// Synced per-group settings for the target plugin (from `.settings.json`), if configured.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_settings: Option<JsonObject>,
    /// Ambient invocation context (interactive editor selection/cursor or hook event slice).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invocation_context: Option<CommandInvocationContext>,
}

/// Zero-`tokio` asynchronous revision stream returned by `SpitiRustPlugin::open_stream`
/// and `PathProvider::open_stream`.
pub trait PluginRevisionStream: Send {
    /// Returns an optional initial revision to emit immediately upon subscription.
    /// Streams with lazy async initial sync return `Ok(None)`.
    fn initial_revision(&mut self) -> Result<Option<u64>, PluginError>;

    /// Awaits the next monotonic revision, returning `Ok(None)` on clean end-of-stream.
    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>>;
}

/// Root trait implemented by every compiled Rust plugin crate.
pub trait SpitiRustPlugin: Send + Sync {
    fn descriptor(&self) -> PluginDescriptor;

    fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
        None
    }

    fn hook_subscriber(&self) -> Option<Arc<dyn PluginHookSubscriber>> {
        None
    }

    /// Applies device-local, non-synced configuration JSON (for example relay
    /// URLs or local credentials loaded from Keychain). Never written to Loro.
    fn update_local_config(&self, _config_json: &str) -> Result<(), PluginError> {
        Ok(())
    }

    /// Notifies a compiled plugin whenever synced root plugin settings for this
    /// plugin hydrate or change in `LocalSettingsIndex`.
    fn on_plugin_settings_changed(&self, _revision: u64, _settings: Option<&JsonObject>) {}

    /// Applies a semantic settings mutation (`upsert_action`, `rename_action`,
    /// `delete_action`, etc.) against the current root plugin settings object
    /// and returns the updated object to persist (or `None` to remove).
    fn mutate_plugin_settings(
        &self,
        mutation_id: &str,
        _params_json: &str,
        _current: Option<&JsonObject>,
    ) -> Result<Option<JsonObject>, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported plugin settings mutation: {mutation_id}"
        )))
    }

    /// Executes a mount-independent read-only query against a compiled plugin
    /// (for example discovering available remote resources while configuring a mount).
    fn query_plugin(&self, query_id: &str, _params_json: &str) -> Result<Vec<u8>, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported plugin query: {query_id}"
        )))
    }

    /// Opens a plugin-defined live revision stream (for example `"session_roster"`).
    fn open_stream(
        &self,
        stream_id: &str,
        _params_json: &str,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported plugin stream: {stream_id}"
        )))
    }

    /// Executes a mount-independent write/mutation action against a compiled plugin
    /// (for example sending a message in a `mosaico://` pane without requiring a sidebar mount).
    fn invoke_plugin_action(
        &self,
        action_id: &str,
        _params_json: &str,
    ) -> Result<ProviderActionResult, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported plugin action: {action_id}"
        )))
    }

    /// Applies a mount editor draft to the current mount options.
    fn patch_mount_options(
        &self,
        _original: &JsonObject,
        _current: &JsonObject,
        _edits_json: &str,
    ) -> Result<JsonObject, PluginError> {
        Err(PluginError::NotFound(
            "patch_mount_options not supported".into(),
        ))
    }

    /// Declares note properties owned by this plugin (stored out-of-band in
    /// `plugin/<note_uuid>` rather than Markdown YAML frontmatter).
    fn owned_property_descriptors(&self) -> Vec<PluginPropertyDescriptor> {
        Vec::new()
    }

    /// Deterministically projects this plugin's per-note CRDT entries into
    /// canonical `(property_key, string_value)` pairs for unified read, search,
    /// View evaluation, and Inspector display.
    fn extract_note_properties(&self, _entries: &[PluginNoteEntry]) -> Vec<(String, String)> {
        Vec::new()
    }

    /// Publishes committed actions through the workspace sidecar journal.
    fn uses_note_action_journal(&self) -> bool {
        false
    }

    /// Declares the note-scoped actions this plugin supports for live command discovery.
    fn note_action_descriptors(&self) -> Vec<PluginActionDescriptor> {
        Vec::new()
    }

    /// Executes a note-scoped plugin action (for example CLI or UI calls routed
    /// through `PluginRegistry` against a real note's `PluginNoteStore`).
    fn invoke_note_action(
        &self,
        _ctx: &PluginNoteActionContext,
        _store: &dyn PluginNoteStore,
        action_id: &str,
        _payload: &serde_json::Value,
    ) -> Result<serde_json::Value, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported note action: {action_id}"
        )))
    }
}

/// Validates that a plugin-returned `rel_path` stays strictly inside its mount.
pub fn validate_rel_path(rel_path: &str) -> Result<&str, PluginError> {
    if rel_path.is_empty() {
        return Ok("");
    }
    if rel_path.starts_with('/') || rel_path.ends_with('/') || rel_path.contains('\\') {
        return Err(PluginError::InvalidAction(format!(
            "rel_path must be mount-relative without leading/trailing slash: {rel_path}"
        )));
    }
    for segment in rel_path.split('/') {
        if segment.is_empty() || segment == "." || segment == ".." {
            return Err(PluginError::InvalidAction(format!(
                "rel_path contains illegal segment: {rel_path}"
            )));
        }
    }
    Ok(rel_path)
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
