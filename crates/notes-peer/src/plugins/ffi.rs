//! Typed UniFFI surface for the Spiti+ plugin host on `LocalNotes`.
//!
//! All `PathProvider` I/O executes strictly OUTSIDE `LocalNotes.store` mutex.

use std::collections::BTreeSet;
use std::time::Duration;

use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PluginCapabilities, PluginDescriptor,
    PluginError, PluginNoteActionContext, PluginNoteActionResult, PluginNoteEntry, PluginNoteStore,
    ProviderAction, ProviderActionResult, ProviderDelta, ResolvedAnchorStatus, ResolvedTextAnchor,
    StatusTone, TextAnchor,
};

use crate::ffi::LocalNotes;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::plugins::config::{
    MountBinding, MountMatcher, parse_group_config_from_map, remove_mount_in_root_json,
    set_plugin_enabled_in_root_json, upsert_mount_in_root_json,
};
use crate::plugins::note_data::LoroPluginNoteStore;
use crate::plugins::router::{MountPointNode, NamespaceRouter, ResolvedPath, UnavailableReason};
use crate::workspace::{CATALOG_ROOM, Catalog};
use crate::workspace_path::WorkspacePath;

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum FfiPluginError {
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("capability denied: {detail}")]
    CapabilityDenied { detail: String },
    #[error("invalid config: {detail}")]
    InvalidConfig { detail: String },
    #[error("invalid action: {detail}")]
    InvalidAction { detail: String },
    #[error("provider failure: {detail}")]
    ProviderFailure { detail: String },
}

impl From<PluginError> for FfiPluginError {
    fn from(value: PluginError) -> Self {
        match value {
            PluginError::NotFound(detail) => Self::NotFound { detail },
            PluginError::CapabilityDenied(detail) => Self::CapabilityDenied { detail },
            PluginError::InvalidConfig(detail) => Self::InvalidConfig { detail },
            PluginError::InvalidAction(detail) => Self::InvalidAction { detail },
            PluginError::ProviderFailure(detail) => Self::ProviderFailure { detail },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginCapabilities {
    pub provides_paths: bool,
    pub supports_write_back: bool,
    pub provides_hooks: bool,
    pub provides_note_actions: bool,
}

impl From<PluginCapabilities> for FfiPluginCapabilities {
    fn from(c: PluginCapabilities) -> Self {
        Self {
            provides_paths: c.provides_paths,
            supports_write_back: c.supports_write_back,
            provides_hooks: c.provides_hooks,
            provides_note_actions: c.provides_note_actions,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiTextAnchor {
    pub start_cursor: Vec<u8>,
    pub end_cursor: Vec<u8>,
    pub exact: String,
    pub prefix: String,
    pub suffix: String,
    pub hint_utf16_start: u32,
}

impl From<TextAnchor> for FfiTextAnchor {
    fn from(a: TextAnchor) -> Self {
        Self {
            start_cursor: a.start_cursor,
            end_cursor: a.end_cursor,
            exact: a.exact,
            prefix: a.prefix,
            suffix: a.suffix,
            hint_utf16_start: a.hint_utf16_start,
        }
    }
}

impl From<FfiTextAnchor> for TextAnchor {
    fn from(a: FfiTextAnchor) -> Self {
        Self {
            start_cursor: a.start_cursor,
            end_cursor: a.end_cursor,
            exact: a.exact,
            prefix: a.prefix,
            suffix: a.suffix,
            hint_utf16_start: a.hint_utf16_start,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiResolvedAnchorStatus {
    Resolved,
    Fallback,
    Orphaned,
}

impl From<ResolvedAnchorStatus> for FfiResolvedAnchorStatus {
    fn from(s: ResolvedAnchorStatus) -> Self {
        match s {
            ResolvedAnchorStatus::Resolved => Self::Resolved,
            ResolvedAnchorStatus::Fallback => Self::Fallback,
            ResolvedAnchorStatus::Orphaned => Self::Orphaned,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiResolvedTextAnchor {
    pub status: FfiResolvedAnchorStatus,
    pub utf16_start: Option<u32>,
    pub utf16_end: Option<u32>,
    pub exact: String,
}

impl From<ResolvedTextAnchor> for FfiResolvedTextAnchor {
    fn from(r: ResolvedTextAnchor) -> Self {
        Self {
            status: r.status.into(),
            utf16_start: r.utf16_start,
            utf16_end: r.utf16_end,
            exact: r.exact,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginNoteEntry {
    pub key: String,
    pub value_json: String,
}

impl From<PluginNoteEntry> for FfiPluginNoteEntry {
    fn from(e: PluginNoteEntry) -> Self {
        Self {
            key: e.key,
            value_json: e.value_json,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginNoteActionResult {
    pub ok: bool,
    pub payload_json: String,
    pub did_mutate: bool,
}

impl From<PluginNoteActionResult> for FfiPluginNoteActionResult {
    fn from(r: PluginNoteActionResult) -> Self {
        Self {
            ok: r.ok,
            payload_json: r.payload_json,
            did_mutate: false,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginDescriptor {
    pub id: String,
    pub display_name: String,
    pub capabilities: FfiPluginCapabilities,
}

impl From<PluginDescriptor> for FfiPluginDescriptor {
    fn from(d: PluginDescriptor) -> Self {
        Self {
            id: d.id.to_string(),
            display_name: d.display_name.to_string(),
            capabilities: d.capabilities.into(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiMountBinding {
    pub id: String,
    pub mount_path: Option<String>,
    pub pattern: Option<String>,
    pub plugin_id: String,
    pub options_json: String,
}

impl From<MountBinding> for FfiMountBinding {
    fn from(b: MountBinding) -> Self {
        let (mount_path, pattern) = match b.matcher {
            MountMatcher::Exact(p) => (Some(p.as_str().to_string()), None),
            MountMatcher::Pattern(pat) => (None, Some(pat)),
        };
        Self {
            id: b.id,
            mount_path,
            pattern,
            plugin_id: b.plugin_id,
            options_json: b.options_json,
        }
    }
}

impl TryFrom<FfiMountBinding> for MountBinding {
    type Error = FfiPluginError;

    fn try_from(b: FfiMountBinding) -> Result<Self, Self::Error> {
        Ok(MountBinding::validated(
            &b.id,
            &b.plugin_id,
            b.mount_path.as_deref(),
            b.pattern.as_deref(),
            &b.options_json,
        )?)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginGroupConfig {
    pub enabled: Vec<String>,
    pub mounts: Vec<FfiMountBinding>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiUnavailableReason {
    NotCompiled,
    DisabledInGroup,
}

impl From<UnavailableReason> for FfiUnavailableReason {
    fn from(r: UnavailableReason) -> Self {
        match r {
            UnavailableReason::NotCompiled => Self::NotCompiled,
            UnavailableReason::DisabledInGroup => Self::DisabledInGroup,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiMountPointNode {
    pub mount_id: String,
    pub logical_path: String,
    pub parent_logical_path: String,
    pub title: String,
    pub plugin_id: String,
    pub available: bool,
    pub unavailable_reason: Option<FfiUnavailableReason>,
}

impl From<MountPointNode> for FfiMountPointNode {
    fn from(n: MountPointNode) -> Self {
        Self {
            mount_id: n.mount_id,
            logical_path: n.logical_path.as_str().to_string(),
            parent_logical_path: n.parent_logical_path.as_str().to_string(),
            title: n.title,
            plugin_id: n.plugin_id,
            available: n.available,
            unavailable_reason: n.unavailable_reason.map(Into::into),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiResolvedPath {
    Loro {
        storage_path: String,
        logical_path: String,
    },
    Plugin {
        plugin_id: String,
        mount_id: String,
        rel_path: String,
        logical_path: String,
        resource_kind: String,
    },
    UnavailablePlugin {
        plugin_id: String,
        mount_id: String,
        logical_path: String,
        reason: FfiUnavailableReason,
    },
    NotFound {
        logical_path: String,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStatusTone {
    Neutral,
    Active,
    Warning,
    Error,
}

impl From<StatusTone> for FfiStatusTone {
    fn from(t: StatusTone) -> Self {
        match t {
            StatusTone::Neutral => Self::Neutral,
            StatusTone::Active => Self::Active,
            StatusTone::Warning => Self::Warning,
            StatusTone::Error => Self::Error,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiVirtualNode {
    pub logical_path: String,
    pub rel_path: String,
    pub title: String,
    pub resource_kind: String,
    pub is_container: bool,
    pub icon: Option<String>,
    pub badge_text: Option<String>,
    pub status_tone: Option<FfiStatusTone>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiVirtualPage {
    pub nodes: Vec<FfiVirtualNode>,
    pub next_cursor: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiNodeCapabilities {
    pub readable: bool,
    pub streamable: bool,
    pub writable: bool,
}

impl From<NodeCapabilities> for FfiNodeCapabilities {
    fn from(c: NodeCapabilities) -> Self {
        Self {
            readable: c.readable,
            streamable: c.streamable,
            writable: c.writable,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiArtifactPayload {
    pub resource_kind: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
    pub cursor: Option<String>,
    pub capabilities: FfiNodeCapabilities,
}

impl From<ArtifactPayload> for FfiArtifactPayload {
    fn from(p: ArtifactPayload) -> Self {
        Self {
            resource_kind: p.resource_kind,
            content_type: p.content_type,
            bytes: p.bytes,
            cursor: p.cursor,
            capabilities: p.capabilities.into(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDeltaKind {
    Upsert,
    Remove,
    Refresh,
}

impl From<DeltaKind> for FfiDeltaKind {
    fn from(k: DeltaKind) -> Self {
        match k {
            DeltaKind::Upsert => Self::Upsert,
            DeltaKind::Remove => Self::Remove,
            DeltaKind::Refresh => Self::Refresh,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiProviderDelta {
    pub cursor: String,
    pub kind: FfiDeltaKind,
    pub payload: Option<FfiArtifactPayload>,
}

impl From<ProviderDelta> for FfiProviderDelta {
    fn from(d: ProviderDelta) -> Self {
        Self {
            cursor: d.cursor,
            kind: d.kind.into(),
            payload: d.payload.map(Into::into),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiProviderActionResult {
    pub ok: bool,
    pub message: Option<String>,
    pub updated_payload: Option<FfiArtifactPayload>,
}

impl From<ProviderActionResult> for FfiProviderActionResult {
    fn from(r: ProviderActionResult) -> Self {
        Self {
            ok: r.ok,
            message: r.message,
            updated_payload: r.updated_payload.map(Into::into),
        }
    }
}

impl LocalNotes {
    /// Snapshots existing Loro paths + synced plugin config + group ID under a single
    /// brief read lock, then drops the lock before any provider I/O executes.
    fn snapshot_namespace_inputs(
        &self,
    ) -> Result<
        (
            Vec<WorkspacePath>,
            crate::plugins::config::PluginGroupConfig,
            String,
        ),
        FfiPluginError,
    > {
        let store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let settings_map =
            Self::path_settings_locked(&store).map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let config = parse_group_config_from_map(&settings_map);
        let catalog_doc =
            store
                .load(CATALOG_ROOM)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        let catalog =
            Catalog::load(&catalog_doc.document).map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let paths: Vec<WorkspacePath> = catalog.entries().map(|e| e.path.clone()).collect();
        let group_id = Self::group_id_locked(&store);
        Ok((paths, config, group_id))
    }

    fn collect_existing_logical_dirs(paths: &[WorkspacePath]) -> Vec<LogicalPath> {
        let resolver = PathResolver::new(paths);
        let mut dirs = BTreeSet::new();
        for p in paths {
            let lp = resolver.logical_for_storage(p);
            let mut cur = lp.parent();
            while let Some(d) = cur {
                if d.is_root() {
                    break;
                }
                if !dirs.insert(d.as_str().to_string()) {
                    break;
                }
                cur = d.parent();
            }
        }
        dirs.into_iter()
            .filter_map(|s| LogicalPath::parse(&s).ok())
            .collect()
    }
}

#[uniffi::export]
impl LocalNotes {
    pub fn compiled_plugins(&self) -> Vec<FfiPluginDescriptor> {
        self.plugin_registry()
            .descriptors()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn plugin_group_config(&self) -> Result<FfiPluginGroupConfig, FfiPluginError> {
        let settings_map = self
            .path_settings()
            .map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let cfg = parse_group_config_from_map(&settings_map);
        Ok(FfiPluginGroupConfig {
            enabled: cfg.enabled,
            mounts: cfg.mounts.into_iter().map(Into::into).collect(),
        })
    }

    pub fn set_plugin_enabled(
        &self,
        plugin_id: String,
        enabled: bool,
    ) -> Result<(), FfiPluginError> {
        self.mutate_root_settings_json(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                Ok(set_plugin_enabled_in_root_json(
                    existing, &plugin_id, enabled,
                )?)
            },
        )
    }

    pub fn upsert_plugin_mount(&self, mount: FfiMountBinding) -> Result<(), FfiPluginError> {
        let binding = MountBinding::try_from(mount)?;
        self.mutate_root_settings_json(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| Ok(upsert_mount_in_root_json(existing, &binding)?),
        )
    }

    pub fn remove_plugin_mount(&self, mount_id: String) -> Result<(), FfiPluginError> {
        self.mutate_root_settings_json(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| Ok(remove_mount_in_root_json(existing, &mount_id)?),
        )
    }

    pub fn workspace_mount_points(&self) -> Result<Vec<FfiMountPointNode>, FfiPluginError> {
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let dirs = Self::collect_existing_logical_dirs(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        Ok(router
            .workspace_mount_points(&dirs)
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn resolve_path(&self, logical_path: String) -> Result<FfiResolvedPath, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router =
            NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id.clone());
        match router.resolve(&lp) {
            Some(ResolvedPath::Loro {
                storage_path,
                logical_path,
            }) => Ok(FfiResolvedPath::Loro {
                storage_path: storage_path.as_str().to_string(),
                logical_path: logical_path.as_str().to_string(),
            }),
            Some(ResolvedPath::Plugin {
                plugin_id,
                mount_id,
                rel_path,
                logical_path,
                options_json,
                ..
            }) => {
                // Determine resource_kind lock-free via provider.stat
                let provider = self
                    .plugin_registry()
                    .path_provider(&plugin_id)
                    .ok_or_else(|| FfiPluginError::NotFound {
                        detail: plugin_id.clone(),
                    })?;
                let ctx = spiti_plugin_api::ProviderContext {
                    group_id,
                    mount_id: mount_id.clone(),
                    options_json,
                };
                let resource_kind = provider
                    .stat(&ctx, &rel_path)
                    .map(|n| n.resource_kind)
                    .unwrap_or_else(|_| format!("{plugin_id}.resource"));
                Ok(FfiResolvedPath::Plugin {
                    plugin_id,
                    mount_id,
                    rel_path,
                    logical_path: logical_path.as_str().to_string(),
                    resource_kind,
                })
            }
            Some(ResolvedPath::UnavailablePlugin {
                plugin_id,
                mount_id,
                logical_path,
                reason,
            }) => Ok(FfiResolvedPath::UnavailablePlugin {
                plugin_id,
                mount_id,
                logical_path: logical_path.as_str().to_string(),
                reason: reason.into(),
            }),
            None => Ok(FfiResolvedPath::NotFound {
                logical_path: lp.as_str().to_string(),
            }),
        }
    }

    pub fn list_virtual_children(
        &self,
        logical_path: String,
        cursor: Option<String>,
        limit: u32,
    ) -> Result<FfiVirtualPage, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, mount_root, rel_path) = router.resolve_provider(&lp)?;
        // Store lock is NOT held here.
        let page = provider.list_children(&ctx, &rel_path, cursor.as_deref(), limit as usize)?;
        let mut nodes = Vec::with_capacity(page.nodes.len());
        for n in page.nodes {
            let joined = NamespaceRouter::join_mount_rel_path(&mount_root, &n.rel_path)?;
            nodes.push(FfiVirtualNode {
                logical_path: joined.as_str().to_string(),
                rel_path: n.rel_path,
                title: n.title,
                resource_kind: n.resource_kind,
                is_container: n.is_container,
                icon: n.icon,
                badge_text: n.badge_text,
                status_tone: n.status_tone.map(Into::into),
            });
        }
        Ok(FfiVirtualPage {
            nodes,
            next_cursor: page.next_cursor,
        })
    }

    pub fn read_virtual_resource(
        &self,
        logical_path: String,
    ) -> Result<FfiArtifactPayload, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        let payload = provider.read(&ctx, &rel_path)?;
        Ok(payload.into())
    }

    pub fn invoke_virtual_action(
        &self,
        logical_path: String,
        action_id: String,
        payload_json: String,
    ) -> Result<FfiProviderActionResult, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        let plugin = self
            .plugin_registry()
            .get(provider.provider_id())
            .ok_or_else(|| FfiPluginError::NotFound {
                detail: provider.provider_id().to_string(),
            })?;
        if !plugin.descriptor().capabilities.supports_write_back {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!(
                    "Plugin `{}` does not support write-back actions",
                    provider.provider_id()
                ),
            });
        }
        let result = provider.invoke(
            &ctx,
            &rel_path,
            ProviderAction {
                action_id,
                payload_json,
            },
        )?;
        Ok(result.into())
    }

    pub fn poll_virtual_delta(
        &self,
        logical_path: String,
        since_cursor: Option<String>,
        timeout_ms: u32,
    ) -> Result<Option<FfiProviderDelta>, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        let delta = provider.poll_delta(
            &ctx,
            &rel_path,
            since_cursor.as_deref(),
            Duration::from_millis(u64::from(timeout_ms)),
        )?;
        Ok(delta.map(Into::into))
    }

    /// Applies device-local, non-synced configuration JSON to a compiled plugin
    /// (in-memory only; never written to Loro or `.settings.json`).
    pub fn set_plugin_local_config(
        &self,
        plugin_id: String,
        config_json: String,
    ) -> Result<(), FfiPluginError> {
        let plugin = self
            .plugin_registry()
            .get(&plugin_id)
            .ok_or_else(|| FfiPluginError::NotFound { detail: plugin_id })?;
        plugin.update_local_config(&config_json)?;
        Ok(())
    }

    /// Executes a mount-independent read-only query against a compiled plugin.
    pub fn query_plugin(
        &self,
        plugin_id: String,
        query_id: String,
        params_json: String,
    ) -> Result<Vec<u8>, FfiPluginError> {
        let plugin = self
            .plugin_registry()
            .get(&plugin_id)
            .ok_or_else(|| FfiPluginError::NotFound { detail: plugin_id })?;
        let bytes = plugin.query_plugin(&query_id, &params_json)?;
        Ok(bytes)
    }

    pub fn read_plugin_note_entries(
        &self,
        logical_path: String,
        plugin_id: String,
    ) -> Result<Vec<FfiPluginNoteEntry>, FfiPluginError> {
        let (note_id, canonical_path, _, config) =
            self.resolve_note_for_plugin_action(&logical_path)?;
        if !config.is_enabled(&plugin_id) {
            return Ok(Vec::new());
        }
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        let entries = note_store.read_entries(&plugin_id)?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    pub fn upsert_plugin_note_entry(
        &self,
        logical_path: String,
        plugin_id: String,
        key: String,
        value_json: String,
    ) -> Result<(), FfiPluginError> {
        let (note_id, canonical_path, _, config) =
            self.resolve_note_for_plugin_action(&logical_path)?;
        if !config.is_enabled(&plugin_id) {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("Plugin `{plugin_id}` is not enabled for this group"),
            });
        }
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        note_store.upsert_entry(&plugin_id, &key, &value_json)?;
        self.nudge_sync();
        Ok(())
    }

    pub fn delete_plugin_note_entry(
        &self,
        logical_path: String,
        plugin_id: String,
        key: String,
    ) -> Result<bool, FfiPluginError> {
        let (note_id, canonical_path, _, config) =
            self.resolve_note_for_plugin_action(&logical_path)?;
        if !config.is_enabled(&plugin_id) {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("Plugin `{plugin_id}` is not enabled for this group"),
            });
        }
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        let deleted = note_store.delete_entry(&plugin_id, &key)?;
        if deleted {
            self.nudge_sync();
        }
        Ok(deleted)
    }

    pub fn create_text_anchor(
        &self,
        logical_path: String,
        utf16_start: u32,
        utf16_end: u32,
    ) -> Result<FfiTextAnchor, FfiPluginError> {
        let (note_id, canonical_path) = self.resolve_note_id_for_plugin(&logical_path)?;
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        let anchor = note_store.create_text_anchor(utf16_start, utf16_end)?;
        Ok(anchor.into())
    }

    pub fn resolve_text_anchors(
        &self,
        logical_path: String,
        anchors: Vec<FfiTextAnchor>,
    ) -> Result<Vec<FfiResolvedTextAnchor>, FfiPluginError> {
        let (note_id, canonical_path) = self.resolve_note_id_for_plugin(&logical_path)?;
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        let core_anchors: Vec<TextAnchor> = anchors.into_iter().map(Into::into).collect();
        let resolved = note_store.resolve_text_anchors(&core_anchors)?;
        Ok(resolved.into_iter().map(Into::into).collect())
    }

    pub fn invoke_plugin_note_action(
        &self,
        logical_path: String,
        plugin_id: String,
        action_id: String,
        payload_json: String,
        author: String,
        role: String,
    ) -> Result<FfiPluginNoteActionResult, FfiPluginError> {
        let (note_id, canonical_path, group_id, config) =
            self.resolve_note_for_plugin_action(&logical_path)?;
        if !config.is_enabled(&plugin_id) {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("Plugin `{plugin_id}` is not enabled for this group"),
            });
        }
        let plugin =
            self.plugin_registry()
                .get(&plugin_id)
                .ok_or_else(|| FfiPluginError::NotFound {
                    detail: plugin_id.clone(),
                })?;
        if !plugin.descriptor().capabilities.provides_note_actions {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("Plugin `{plugin_id}` does not support note actions"),
            });
        }
        let note_store =
            LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path.clone());
        let ctx = PluginNoteActionContext {
            group_id,
            logical_path: canonical_path,
            author,
            role,
        };
        let result = plugin.invoke_note_action(&ctx, &note_store, &action_id, &payload_json)?;
        let did_mutate = note_store.did_mutate();
        if did_mutate {
            self.notify_local_data_changed();
            self.nudge_sync();
        }
        Ok(FfiPluginNoteActionResult {
            ok: result.ok,
            payload_json: result.payload_json,
            did_mutate,
        })
    }
}

impl LocalNotes {
    fn resolve_note_id_for_plugin(
        &self,
        logical_path: &str,
    ) -> Result<(uuid::Uuid, String), FfiPluginError> {
        let (id, path, _, _) = self.resolve_note_for_plugin_action(logical_path)?;
        Ok((id, path))
    }

    fn resolve_note_for_plugin_action(
        &self,
        logical_path: &str,
    ) -> Result<
        (
            uuid::Uuid,
            String,
            String,
            crate::plugins::config::PluginGroupConfig,
        ),
        FfiPluginError,
    > {
        let lp = LogicalPath::parse(logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let settings_map =
            Self::path_settings_locked(&store).map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let config = parse_group_config_from_map(&settings_map);
        let group_id = Self::group_id_locked(&store);
        let catalog_doc =
            store
                .load(CATALOG_ROOM)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        let catalog =
            Catalog::load(&catalog_doc.document).map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let entries: Vec<_> = catalog.entries().collect();
        let paths: Vec<WorkspacePath> = entries.iter().map(|e| e.path.clone()).collect();
        let resolver = PathResolver::new(&paths);
        let storage_path =
            resolver
                .resolve_existing(&lp)
                .ok_or_else(|| FfiPluginError::NotFound {
                    detail: format!("note not found: {}", lp.as_str()),
                })?;
        let entry = entries
            .iter()
            .find(|e| e.path == storage_path)
            .ok_or_else(|| FfiPluginError::NotFound {
                detail: format!("note catalog entry missing: {}", lp.as_str()),
            })?;
        Ok((entry.document, lp.as_str().to_string(), group_id, config))
    }
}
