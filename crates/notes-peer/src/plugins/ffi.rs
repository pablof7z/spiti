//! Typed UniFFI surface for the Spiti+ plugin host on `LocalNotes`.
//!
//! All `PathProvider` I/O executes strictly OUTSIDE `LocalNotes.store` mutex.

use std::collections::BTreeSet;
use std::time::Duration;

use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PluginCapabilities, PluginDescriptor,
    PluginError, ProviderAction, ProviderActionResult, ProviderDelta, StatusTone,
};

use crate::ffi::LocalNotes;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::plugins::config::{
    MountBinding, parse_group_config_from_map, remove_mount_in_root_json,
    set_plugin_enabled_in_root_json, upsert_mount_in_root_json,
};
use crate::plugins::router::{MountPointNode, NamespaceRouter, ResolvedPath, UnavailableReason};
use crate::workspace::{CATALOG_ROOM, Catalog};
use crate::workspace_path::WorkspacePath;

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum FfiPluginError {
    #[error("not found: {message}")]
    NotFound { message: String },
    #[error("capability denied: {message}")]
    CapabilityDenied { message: String },
    #[error("invalid config: {message}")]
    InvalidConfig { message: String },
    #[error("invalid action: {message}")]
    InvalidAction { message: String },
    #[error("provider failure: {message}")]
    ProviderFailure { message: String },
}

impl From<PluginError> for FfiPluginError {
    fn from(value: PluginError) -> Self {
        match value {
            PluginError::NotFound(message) => Self::NotFound { message },
            PluginError::CapabilityDenied(message) => Self::CapabilityDenied { message },
            PluginError::InvalidConfig(message) => Self::InvalidConfig { message },
            PluginError::InvalidAction(message) => Self::InvalidAction { message },
            PluginError::ProviderFailure(message) => Self::ProviderFailure { message },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginCapabilities {
    pub provides_paths: bool,
    pub supports_write_back: bool,
    pub provides_hooks: bool,
}

impl From<PluginCapabilities> for FfiPluginCapabilities {
    fn from(c: PluginCapabilities) -> Self {
        Self {
            provides_paths: c.provides_paths,
            supports_write_back: c.supports_write_back,
            provides_hooks: c.provides_hooks,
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
        Self {
            id: b.id,
            mount_path: b.mount_path.map(|p| p.as_str().to_string()),
            pattern: b.pattern,
            plugin_id: b.plugin_id,
            options_json: b.options_json,
        }
    }
}

impl TryFrom<FfiMountBinding> for MountBinding {
    type Error = FfiPluginError;

    fn try_from(b: FfiMountBinding) -> Result<Self, Self::Error> {
        let mount_path =
            match b.mount_path {
                Some(ref s) if !s.trim().is_empty() => Some(LogicalPath::parse(s).map_err(
                    |_| FfiPluginError::InvalidConfig {
                        message: format!("invalid mount_path: {s}"),
                    },
                )?),
                _ => None,
            };
        let pattern = b.pattern.filter(|s| !s.trim().is_empty());
        Ok(MountBinding {
            id: b.id,
            mount_path,
            pattern,
            plugin_id: b.plugin_id,
            options_json: b.options_json,
        })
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
    /// Snapshots existing Loro paths + synced plugin config under a brief read lock,
    /// then drops the lock before any provider I/O executes.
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
        let settings_map = self
            .path_settings()
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })?;
        let config = parse_group_config_from_map(&settings_map);

        let paths: Vec<WorkspacePath> = {
            let store = self
                .store_lock()
                .map_err(|e| FfiPluginError::ProviderFailure { message: e })?;
            let catalog_doc =
                store
                    .load(CATALOG_ROOM)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        message: e.to_string(),
                    })?;
            let catalog = Catalog::load(&catalog_doc.document).map_err(|e| {
                FfiPluginError::ProviderFailure {
                    message: e.to_string(),
                }
            })?;
            catalog.entries().map(|e| e.path.clone()).collect()
        };

        let group_id = self.group_id_string();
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
                message: e.to_string(),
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
        let settings_map = self
            .path_settings()
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })?;
        let existing = settings_map
            .get("/")
            .or_else(|| settings_map.get(""))
            .map(String::as_str);
        let updated = set_plugin_enabled_in_root_json(existing, &plugin_id, enabled)?;
        self.set_path_settings("/".to_string(), Some(updated))
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })
    }

    pub fn upsert_plugin_mount(&self, mount: FfiMountBinding) -> Result<(), FfiPluginError> {
        let binding = MountBinding::try_from(mount)?;
        let settings_map = self
            .path_settings()
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })?;
        let existing = settings_map
            .get("/")
            .or_else(|| settings_map.get(""))
            .map(String::as_str);
        let updated = upsert_mount_in_root_json(existing, &binding)?;
        self.set_path_settings("/".to_string(), Some(updated))
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })
    }

    pub fn remove_plugin_mount(&self, mount_id: String) -> Result<(), FfiPluginError> {
        let settings_map = self
            .path_settings()
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })?;
        let existing = settings_map
            .get("/")
            .or_else(|| settings_map.get(""))
            .map(String::as_str);
        let updated = remove_mount_in_root_json(existing, &mount_id)?;
        self.set_path_settings("/".to_string(), Some(updated))
            .map_err(|e| FfiPluginError::ProviderFailure {
                message: e.to_string(),
            })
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
            message: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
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
                        message: plugin_id.clone(),
                    })?;
                let ctx = spiti_plugin_api::ProviderContext {
                    group_id: self.group_id_string(),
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
            message: format!("invalid logical path: {logical_path}"),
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
            message: format!("invalid logical path: {logical_path}"),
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
            message: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        let plugin = self
            .plugin_registry()
            .get(provider.provider_id())
            .ok_or_else(|| FfiPluginError::NotFound {
                message: provider.provider_id().to_string(),
            })?;
        if !plugin.descriptor().capabilities.supports_write_back {
            return Err(FfiPluginError::CapabilityDenied {
                message: format!(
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
            message: format!("invalid logical path: {logical_path}"),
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
}
