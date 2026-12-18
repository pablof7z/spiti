//! Leaf provider-facing plugin API for Spiti+.
//!
//! This crate intentionally has zero dependency on `notes-peer`, `LogicalPath`,
//! `WorkspacePath`, or host routing/config types. Every `PathProvider` speaks
//! strictly in mount-relative `rel_path` strings on both inputs and outputs.

use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use thiserror::Error;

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
}

/// Static metadata describing a compiled Rust plugin.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginDescriptor {
    pub id: &'static str,
    pub display_name: &'static str,
    pub capabilities: PluginCapabilities,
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
    pub options_json: String,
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeltaKind {
    Upsert,
    Remove,
    Refresh,
}

/// Incremental update returned by `PathProvider::poll_delta`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderDelta {
    pub cursor: String,
    pub kind: DeltaKind,
    pub payload: Option<ArtifactPayload>,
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
    pub ok: bool,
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

    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError>;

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
    pub properties_json: String,
    pub is_local_edit: bool,
    pub is_agent_edit: bool,
}

/// Compiled background hook subscriber invoked by `spiti daemon` for enabled groups.
pub trait PluginHookSubscriber: Send + Sync {
    fn subscriber_id(&self) -> &'static str;

    fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError>;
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

    /// Executes a mount-independent read-only query against a compiled plugin
    /// (for example discovering available remote resources while configuring a mount).
    fn query_plugin(&self, query_id: &str, _params_json: &str) -> Result<Vec<u8>, PluginError> {
        Err(PluginError::NotFound(format!(
            "unsupported plugin query: {query_id}"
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
}
