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

use spiti_plugin_api::PATCH_MOUNT_OPTIONS_QUERY;

use crate::ffi::LocalNotes;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::path_scope::PathScope;
use crate::plugins::config::{
    MountBinding, MountMatcher, MountOptionsUpdate, active_mount_scope, parse_exact_mount_path,
    parse_group_mounts, parse_group_mounts_from_map, parse_group_plugin_settings,
    remove_mount_in_root_json, set_plugin_settings_in_root_json,
    update_mount_options_in_settings_json, upsert_mount_in_root_json,
};
use crate::plugins::note_data::LoroPluginNoteStore;
use crate::plugins::router::{MountPointNode, NamespaceRouter, ResolvedPath};
use crate::workspace::{CATALOG_ROOM, Catalog};
use crate::workspace_path::WorkspacePath;

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum FfiPluginError {
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("conflict: {detail}")]
    Conflict { detail: String },
    #[error("capability denied: {detail}")]
    CapabilityDenied { detail: String },
    #[error("invalid config: {detail}")]
    InvalidConfig { detail: String },
    #[error("invalid action: {detail}")]
    InvalidAction { detail: String },
    #[error("provider failure: {detail}")]
    ProviderFailure { detail: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCommandOutputField {
    pub id: String,
    pub label: String,
    pub semantic_type: String,
    pub may_be_missing: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCompiledHeadlessAction {
    pub action_id: String,
    pub canonical_id: String,
    pub output_fields: Vec<FfiCommandOutputField>,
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
pub struct FfiPluginNoteProperty {
    pub storage_path: String,
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub value: String,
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
    #[uniffi(default = None)]
    pub source_token: Option<String>,
}

fn mount_source_token(group_id: &str, scope: &str) -> String {
    serde_json::json!([group_id, scope]).to_string()
}

/// Validates an exact mount path through the same parser as the stored binding.
#[uniffi::export]
pub fn canonical_plugin_mount_path(
    path: String,
    relative_to: Option<String>,
) -> Result<String, FfiPluginError> {
    let path = path.trim();
    let target = match relative_to {
        Some(scope) if !path.is_empty() && !path.starts_with('/') => {
            let scope =
                LogicalPath::parse(&scope).map_err(|error| FfiPluginError::InvalidConfig {
                    detail: error.to_string(),
                })?;
            format!("{}/{}", scope.as_str().trim_end_matches('/'), path)
        }
        _ => path.to_owned(),
    };
    Ok(parse_exact_mount_path(&target)?.as_str().to_string())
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
            source_token: None,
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
pub struct FfiMountPointNode {
    pub mount_id: String,
    pub logical_path: String,
    pub parent_logical_path: String,
    pub title: String,
    pub plugin_id: String,
    pub available: bool,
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
    /// Snapshots existing Loro paths + synced plugin mounts + group ID under a single
    /// brief read lock, then drops the lock before any provider I/O executes.
    fn snapshot_namespace_inputs(
        &self,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String, PathScope), FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        self.namespace_inputs_locked(&store)
    }

    fn namespace_inputs_locked(
        &self,
        store: &crate::checkpoint::CheckpointStore,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String, PathScope), FfiPluginError> {
        let own_scope =
            self.own_scope_locked(store)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        let settings_map = Self::path_settings_locked(store, &own_scope).map_err(|e| {
            FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            }
        })?;
        let mut mounts = parse_group_mounts_from_map(&settings_map);
        if !own_scope.is_unrestricted() {
            mounts.retain(|binding| match &binding.matcher {
                MountMatcher::Exact(lp) => own_scope.matches_logical(lp),
                MountMatcher::Pattern(pat) => own_scope.matches_mount_pattern(pat),
            });
        }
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
        let group_id = Self::group_id_locked(store);
        Ok((paths, mounts, group_id, own_scope))
    }

    fn check_unoccupied_mount_path(
        &self,
        store: &crate::checkpoint::CheckpointStore,
        path: &LogicalPath,
    ) -> Result<(), FfiPluginError> {
        let (paths, config, group, own_scope) = self.namespace_inputs_locked(store)?;
        if !own_scope.matches_logical(path) {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("mount path outside peer path scope: {}", path.as_str()),
            });
        }
        let resolver = PathResolver::new(&paths);
        let directories = Self::collect_existing_logical_dirs(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group);
        let occupied = router.resolve(path).is_some()
            || directories
                .iter()
                .any(|directory| directory.comparison_key() == path.comparison_key());
        if occupied {
            return Err(FfiPluginError::Conflict {
                detail: "That path already exists. Choose a new path.".to_owned(),
            });
        }
        Ok(())
    }

    /// Replaces options only if the active binding still matches the caller's snapshot.
    fn update_plugin_mount_options(
        &self,
        expected: FfiMountBinding,
        options_json: String,
    ) -> Result<(), FfiPluginError> {
        let source_token = expected.source_token.clone();
        let expected = MountBinding::try_from(expected)?;
        let store_failure = |e: crate::ffi::WorkspaceError| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        };
        let missing = || FfiPluginError::NotFound {
            detail: "This mount is no longer available.".to_string(),
        };
        let conflict = || FfiPluginError::Conflict {
            detail: "This mount changed. Reopen it before saving.".to_string(),
        };
        self.mutate_settings_json(
            store_failure,
            |store| {
                let own_scope =
                    self.own_scope_locked(store)
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let scopes =
                    Self::path_settings_locked(store, &own_scope).map_err(store_failure)?;
                let scope = active_mount_scope(scopes, &expected.id).ok_or_else(missing)?;
                let current_token = mount_source_token(&Self::group_id_locked(store), &scope);
                if source_token.as_deref() != Some(current_token.as_str()) {
                    return Err(conflict());
                }
                Ok(scope)
            },
            |existing| match update_mount_options_in_settings_json(
                existing,
                &expected,
                &options_json,
            )? {
                MountOptionsUpdate::Applied(updated) => Ok(updated),
                MountOptionsUpdate::Conflict => Err(conflict()),
                MountOptionsUpdate::Missing => Err(missing()),
            },
        )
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

    pub fn compiled_headless_action(
        &self,
        plugin_id: String,
        action_id: String,
    ) -> Result<Option<FfiCompiledHeadlessAction>, FfiPluginError> {
        let command_id = spiti_plugin_api::canonical_plugin_command_id(&plugin_id, &action_id)?;
        let descriptor = self
            .plugin_registry()
            .command_descriptors()?
            .into_iter()
            .find(|command| {
                command.id == command_id
                    && command.execution_mode == spiti_plugin_api::CommandExecutionMode::Headless
            });
        Ok(descriptor.map(|command| FfiCompiledHeadlessAction {
            action_id,
            canonical_id: command.id,
            output_fields: command
                .output_fields
                .into_iter()
                .map(|field| FfiCommandOutputField {
                    id: field.id,
                    label: field.label,
                    semantic_type: field.semantic_type,
                    may_be_missing: field.may_be_missing,
                })
                .collect(),
        }))
    }

    /// Returns synced plugin mounts visible within this peer's `PathScope`.
    pub fn plugin_mounts(&self) -> Result<Vec<FfiMountBinding>, FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
        let settings = Self::path_settings_locked(&store, &own_scope)
            .map_err(|error| FfiPluginError::ProviderFailure {
                detail: error.to_string(),
            })?
            .into_iter()
            .collect();
        let group = Self::group_id_locked(&store);
        let mounts = parse_group_mounts(&settings);
        Ok(mounts
            .into_values()
            .filter(|(_, binding)| match &binding.matcher {
                MountMatcher::Exact(lp) => own_scope.matches_logical(lp),
                MountMatcher::Pattern(pat) => own_scope.matches_mount_pattern(pat),
            })
            .map(|(scope, binding)| {
                let mut binding = FfiMountBinding::from(binding);
                binding.source_token = Some(mount_source_token(&group, scope));
                binding
            })
            .collect())
    }

    pub fn plugin_group_settings_json(
        &self,
        plugin_id: String,
    ) -> Result<Option<String>, FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
        let settings = Self::path_settings_locked(&store, &own_scope)
            .map_err(|error| FfiPluginError::ProviderFailure {
                detail: error.to_string(),
            })?
            .into_iter()
            .collect();
        let plugin_settings = parse_group_plugin_settings(&settings);
        Ok(plugin_settings.get(&plugin_id).cloned())
    }

    pub fn set_plugin_group_settings_json(
        &self,
        plugin_id: String,
        settings_json: String,
    ) -> Result<(), FfiPluginError> {
        self.mutate_root_settings_json(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                Ok(set_plugin_settings_in_root_json(
                    existing,
                    &plugin_id,
                    &settings_json,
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

    /// Commits a provider-owned mount draft in the group that opened the editor.
    pub fn save_plugin_mount_options(
        &self,
        expected_group_id: String,
        plugin_id: String,
        original: Option<FfiMountBinding>,
        path: Option<String>,
        edits_json: String,
    ) -> Result<FfiMountBinding, FfiPluginError> {
        let changed_group = || FfiPluginError::Conflict {
            detail: "The active group changed. Reopen the mount editor.".to_owned(),
        };
        {
            let store = self
                .store_lock()
                .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
            if !Self::group_id_locked(&store).eq_ignore_ascii_case(&expected_group_id) {
                return Err(changed_group());
            }
        }
        let mut current = match original.as_ref() {
            Some(original) => {
                let active = self
                    .plugin_mounts()?
                    .into_iter()
                    .find(|mount| mount.plugin_id == plugin_id && mount.id == original.id)
                    .ok_or_else(|| FfiPluginError::NotFound {
                        detail: "This mount is no longer available.".to_owned(),
                    })?;
                if active.source_token != original.source_token
                    || active.mount_path != original.mount_path
                    || active.pattern != original.pattern
                {
                    return Err(FfiPluginError::Conflict {
                        detail: "This mount changed. Reopen it before saving.".to_owned(),
                    });
                }
                active
            }
            None => FfiMountBinding {
                id: uuid::Uuid::new_v4().to_string(),
                mount_path: Some(canonical_plugin_mount_path(path.unwrap_or_default(), None)?),
                pattern: None,
                plugin_id,
                options_json: "{}".to_owned(),
                source_token: None,
            },
        };

        let parse_json = |raw: &str| {
            serde_json::from_str::<serde_json::Value>(raw).map_err(|error| {
                FfiPluginError::InvalidConfig {
                    detail: error.to_string(),
                }
            })
        };
        let request = serde_json::json!({
            "original": parse_json(original.as_ref().map_or("{}", |binding| &binding.options_json))?,
            "current": parse_json(&current.options_json)?,
            "draft": parse_json(&edits_json)?,
        });
        let patched = self.query_plugin(
            current.plugin_id.clone(),
            PATCH_MOUNT_OPTIONS_QUERY.to_owned(),
            request.to_string(),
        )?;
        let options =
            String::from_utf8(patched).map_err(|error| FfiPluginError::InvalidConfig {
                detail: error.to_string(),
            })?;

        if original.is_some() {
            self.update_plugin_mount_options(current.clone(), options.clone())?;
        } else {
            let binding = MountBinding::try_from(FfiMountBinding {
                options_json: options.clone(),
                ..current.clone()
            })?;
            let MountMatcher::Exact(logical_path) = &binding.matcher else {
                return Err(FfiPluginError::InvalidConfig {
                    detail: "A new mount requires an exact path.".to_owned(),
                });
            };
            self.mutate_settings_json(
                |error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                },
                |store| {
                    if !Self::group_id_locked(store).eq_ignore_ascii_case(&expected_group_id) {
                        return Err(changed_group());
                    }
                    self.check_unoccupied_mount_path(store, logical_path)?;
                    Ok("/".to_owned())
                },
                |existing| Ok(upsert_mount_in_root_json(existing, &binding)?),
            )?;
            current.source_token = Some(mount_source_token(
                &expected_group_id.to_ascii_lowercase(),
                "/",
            ));
        }
        current.options_json = options;
        Ok(current)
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
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let dirs = Self::collect_existing_logical_dirs(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        Ok(router
            .workspace_mount_points(&dirs)
            .into_iter()
            .filter(|node| own_scope.matches_logical(&node.logical_path))
            .map(Into::into)
            .collect())
    }

    pub fn resolve_path(&self, logical_path: String) -> Result<FfiResolvedPath, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        if !own_scope.matches_logical(&lp) {
            return Ok(FfiResolvedPath::NotFound {
                logical_path: lp.as_str().to_string(),
            });
        }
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
            }) => Ok(FfiResolvedPath::UnavailablePlugin {
                plugin_id,
                mount_id,
                logical_path: logical_path.as_str().to_string(),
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
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        if !own_scope.matches_logical(&lp) {
            return Err(FfiPluginError::NotFound {
                detail: format!("path outside peer path scope: {}", lp.as_str()),
            });
        }
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, mount_root, rel_path) = router.resolve_provider(&lp)?;
        // Store lock is NOT held here.
        let page = provider.list_children(&ctx, &rel_path, cursor.as_deref(), limit as usize)?;
        let mut nodes = Vec::with_capacity(page.nodes.len());
        for n in page.nodes {
            let joined = NamespaceRouter::join_mount_rel_path(&mount_root, &n.rel_path)?;
            if !own_scope.matches_logical(&joined) {
                continue;
            }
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
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        if !own_scope.matches_logical(&lp) {
            return Err(FfiPluginError::NotFound {
                detail: format!("path outside peer path scope: {}", lp.as_str()),
            });
        }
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
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        if !own_scope.matches_logical(&lp) {
            return Err(FfiPluginError::CapabilityDenied {
                detail: format!("path outside peer path scope: {}", lp.as_str()),
            });
        }
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        let descriptor = self
            .plugin_registry()
            .descriptor(provider.provider_id())
            .ok_or_else(|| FfiPluginError::NotFound {
                detail: provider.provider_id().to_string(),
            })?;
        if !descriptor.capabilities.supports_write_back {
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
        let (paths, config, group_id, own_scope) = self.snapshot_namespace_inputs()?;
        if !own_scope.matches_logical(&lp) {
            return Err(FfiPluginError::NotFound {
                detail: format!("path outside peer path scope: {}", lp.as_str()),
            });
        }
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
        self.plugin_registry()
            .update_local_config(&plugin_id, &config_json)?;
        Ok(())
    }

    /// Executes a mount-independent read-only query against a compiled plugin.
    pub fn query_plugin(
        &self,
        plugin_id: String,
        query_id: String,
        params_json: String,
    ) -> Result<Vec<u8>, FfiPluginError> {
        let bytes = self
            .plugin_registry()
            .query_plugin(&plugin_id, &query_id, &params_json)?;
        Ok(bytes)
    }

    /// Executes a mount-independent write action against a compiled plugin.
    pub fn invoke_plugin_action(
        &self,
        plugin_id: String,
        action_id: String,
        params_json: String,
    ) -> Result<FfiProviderActionResult, FfiPluginError> {
        let result =
            self.plugin_registry()
                .invoke_plugin_action(&plugin_id, &action_id, &params_json)?;
        Ok(result.into())
    }

    /// Returns canonical lowercase keys for all note properties owned by compiled plugins.
    pub fn plugin_owned_property_keys(&self) -> Vec<String> {
        self.plugin_registry().owned_property_keys()
    }

    /// Returns all persisted plugin-owned note properties across active notes in this group
    /// for currently enabled plugins.
    ///
    /// On path-scoped peers, root `.settings.json` (which holds `plugins.enabled`) is
    /// intentionally not replicated, so plugin note reads/actions stay disabled while in-scope
    /// `plugin/<note_id>` sidecar rooms still replicate cleanly for round-trip fidelity.
    pub fn read_all_plugin_note_properties(
        &self,
    ) -> Result<Vec<FfiPluginNoteProperty>, FfiPluginError> {
        let mut store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        let entries =
            store
                .search_catalog_winners()
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        let scoped_resolver = (!own_scope.is_unrestricted()).then(|| {
            let all_paths: Vec<WorkspacePath> = entries
                .iter()
                .filter_map(|(_, path)| WorkspacePath::parse(path).ok())
                .collect();
            PathResolver::new(&all_paths)
        });
        let registry = self.plugin_registry();
        let mut out = Vec::new();
        for (room, storage_path) in entries {
            if let Some(resolver) = &scoped_resolver {
                let Ok(wp) = WorkspacePath::parse(&storage_path) else {
                    continue;
                };
                if !own_scope.matches_workspace_path(&wp, resolver) {
                    continue;
                }
            }
            let Some(note_id) = room
                .strip_prefix("note/")
                .and_then(|raw| uuid::Uuid::parse_str(raw).ok())
            else {
                continue;
            };
            let plugin_room = crate::plugins::note_data::plugin_data_room(note_id);
            if !store
                .contains(&plugin_room)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?
            {
                continue;
            }
            let plugin_cp =
                store
                    .load(&plugin_room)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        detail: e.to_string(),
                    })?;
            for prop in registry.extract_note_properties_from_doc(&plugin_cp.document) {
                out.push(FfiPluginNoteProperty {
                    storage_path: storage_path.clone(),
                    plugin_id: prop.plugin_id,
                    key: prop.key,
                    label: prop.label,
                    value: prop.value,
                });
            }
        }
        Ok(out)
    }

    pub fn read_plugin_note_entries(
        &self,
        logical_path: String,
        plugin_id: String,
    ) -> Result<Vec<FfiPluginNoteEntry>, FfiPluginError> {
        let (note_id, canonical_path, _) =
            self.resolve_note_for_plugin_action(&logical_path, false)?;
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
        let (note_id, canonical_path, _) =
            self.resolve_note_for_plugin_action(&logical_path, true)?;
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
        let (note_id, canonical_path, _) =
            self.resolve_note_for_plugin_action(&logical_path, true)?;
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
        let (note_id, canonical_path) = self.resolve_note_id_for_plugin(&logical_path, true)?;
        let note_store = LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path);
        let anchor = note_store.create_text_anchor(utf16_start, utf16_end)?;
        Ok(anchor.into())
    }

    pub fn resolve_text_anchors(
        &self,
        logical_path: String,
        anchors: Vec<FfiTextAnchor>,
    ) -> Result<Vec<FfiResolvedTextAnchor>, FfiPluginError> {
        let (note_id, canonical_path) = self.resolve_note_id_for_plugin(&logical_path, false)?;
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
        invocation_context_json: Option<String>,
    ) -> Result<FfiPluginNoteActionResult, FfiPluginError> {
        let invocation_context = match invocation_context_json {
            Some(ref raw) if !raw.trim().is_empty() => {
                let parsed: spiti_plugin_api::CommandInvocationContext = serde_json::from_str(raw)
                    .map_err(|e| FfiPluginError::InvalidAction {
                        detail: format!("invalid invocation_context_json: {e}"),
                    })?;
                Some(parsed)
            }
            _ => None,
        };
        self.invoke_plugin_note_action_with_context(
            logical_path,
            plugin_id,
            action_id,
            payload_json,
            author,
            role,
            invocation_context,
        )
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    /// Asynchronously waits for a compiled plugin's live stream (such as
    /// `"session_roster"`) to advance past `after_rev`, returning the new
    /// monotonic revision.
    pub async fn wait_plugin_stream_change(
        &self,
        plugin_id: String,
        stream_id: String,
        after_rev: u64,
    ) -> Result<u64, FfiPluginError> {
        let rev = self
            .plugin_registry()
            .wait_stream_change(&plugin_id, &stream_id, after_rev)
            .await?;
        Ok(rev)
    }
}

impl LocalNotes {
    /// Rust-internal variant of `invoke_plugin_note_action` that forwards a typed
    /// `CommandInvocationContext` (for example `HookEvent` from `spiti-host` hooks).
    #[allow(clippy::too_many_arguments)]
    pub fn invoke_plugin_note_action_with_context(
        &self,
        logical_path: String,
        plugin_id: String,
        action_id: String,
        payload_json: String,
        author: String,
        role: String,
        invocation_context: Option<spiti_plugin_api::CommandInvocationContext>,
    ) -> Result<FfiPluginNoteActionResult, FfiPluginError> {
        let (note_id, canonical_path, group_id) =
            self.resolve_note_for_plugin_action(&logical_path, true)?;
        let commit_message = if role.eq_ignore_ascii_case("agent") && !author.trim().is_empty() {
            Some(crate::history::format_agent_session_message(&author, None))
        } else {
            None
        };
        let note_store =
            LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path.clone())
                .with_commit_message(commit_message);
        let group_settings_json = self.plugin_group_settings_json(plugin_id.clone())?;
        let ctx = PluginNoteActionContext {
            group_id,
            logical_path: canonical_path,
            author,
            role,
            group_settings_json,
            invocation_context,
        };
        let action_result = self.plugin_registry().invoke_note_action(
            &plugin_id,
            &ctx,
            &note_store,
            &action_id,
            &payload_json,
        );
        let did_mutate = note_store.did_mutate();
        if did_mutate {
            self.notify_local_data_changed();
            self.nudge_sync();
        }
        let result = action_result?;
        Ok(FfiPluginNoteActionResult {
            ok: result.ok,
            payload_json: result.payload_json,
            did_mutate,
        })
    }

    fn resolve_note_id_for_plugin(
        &self,
        logical_path: &str,
        for_mutation: bool,
    ) -> Result<(uuid::Uuid, String), FfiPluginError> {
        let (id, path, _) = self.resolve_note_for_plugin_action(logical_path, for_mutation)?;
        Ok((id, path))
    }

    fn resolve_note_for_plugin_action(
        &self,
        logical_path: &str,
        for_mutation: bool,
    ) -> Result<(uuid::Uuid, String, String), FfiPluginError> {
        let lp = LogicalPath::parse(logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        if !own_scope.matches_logical(&lp) {
            let detail = format!("note path outside peer path scope: {}", lp.as_str());
            return Err(if for_mutation {
                FfiPluginError::CapabilityDenied { detail }
            } else {
                FfiPluginError::NotFound { detail }
            });
        }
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
        Ok((entry.document, lp.as_str().to_string(), group_id))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use spiti_plugin_api::{
        PathProvider, PluginActionDescriptor, PluginCapabilities, PluginDescriptor, PluginError,
        PluginHookContext, PluginHookSubscriber, PluginNoteActionContext, PluginNoteActionResult,
        PluginNoteStore, ProviderAction, ProviderActionResult, ProviderContext, ProviderDelta,
        SpitiRustPlugin, VirtualNode, VirtualPage,
    };
    use std::sync::{Arc, Mutex};

    use crate::checkpoint::CheckpointStore;
    use crate::plugins::PluginRegistry;

    struct PanickingPathProvider;

    impl PathProvider for PanickingPathProvider {
        fn provider_id(&self) -> &'static str {
            "panic-plugin"
        }

        fn list_children(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
            _cursor: Option<&str>,
            _limit: usize,
        ) -> Result<VirtualPage, PluginError> {
            panic!("boom in list_children")
        }

        fn stat(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
        ) -> Result<VirtualNode, PluginError> {
            panic!("boom in stat")
        }

        fn read(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
        ) -> Result<ArtifactPayload, PluginError> {
            panic!("boom in read")
        }

        fn poll_delta(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
            _since_cursor: Option<&str>,
            _timeout: Duration,
        ) -> Result<Option<ProviderDelta>, PluginError> {
            panic!("boom in poll_delta")
        }

        fn invoke(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
            _action: ProviderAction,
        ) -> Result<ProviderActionResult, PluginError> {
            panic!("boom in invoke")
        }
    }

    struct PanickingHookSub;

    impl PluginHookSubscriber for PanickingHookSub {
        fn subscriber_id(&self) -> &'static str {
            "panic-plugin"
        }

        fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
            panic!("boom in on_note_event")
        }
    }

    struct PanickingPlugin;

    impl SpitiRustPlugin for PanickingPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "panic-plugin",
                display_name: "Panic Plugin",
                capabilities: PluginCapabilities {
                    provides_paths: true,
                    supports_write_back: true,
                    provides_hooks: true,
                    provides_note_actions: true,
                },
            }
        }

        fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
            Some(Arc::new(PanickingPathProvider))
        }

        fn hook_subscriber(&self) -> Option<Arc<dyn PluginHookSubscriber>> {
            Some(Arc::new(PanickingHookSub))
        }

        fn update_local_config(&self, _config_json: &str) -> Result<(), PluginError> {
            panic!("boom in update_local_config")
        }

        fn query_plugin(
            &self,
            _query_id: &str,
            _params_json: &str,
        ) -> Result<Vec<u8>, PluginError> {
            panic!("boom in query_plugin")
        }

        fn invoke_note_action(
            &self,
            _ctx: &PluginNoteActionContext,
            store: &dyn PluginNoteStore,
            action_id: &str,
            payload_json: &str,
        ) -> Result<PluginNoteActionResult, PluginError> {
            match action_id {
                "panic-before-write" => panic!("boom before write"),
                "panic-after-write" => {
                    store.upsert_entry("panic-plugin", "partial", r#"{"step":"committed"}"#)?;
                    panic!("boom after write")
                }
                "ok-write" => {
                    store.upsert_entry("panic-plugin", "healthy", payload_json)?;
                    Ok(PluginNoteActionResult {
                        ok: true,
                        payload_json: r#"{"status":"ok"}"#.to_string(),
                    })
                }
                other => Err(PluginError::NotFound(other.to_string())),
            }
        }
    }

    struct PanickingLookupPlugin;

    impl SpitiRustPlugin for PanickingLookupPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "panic-lookup",
                display_name: "Panic Lookup",
                capabilities: PluginCapabilities::default(),
            }
        }

        fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
            panic!("boom in path_provider lookup")
        }

        fn hook_subscriber(&self) -> Option<Arc<dyn PluginHookSubscriber>> {
            panic!("boom in hook_subscriber lookup")
        }

        fn note_action_descriptors(&self) -> Vec<PluginActionDescriptor> {
            panic!("boom in note_action_descriptors")
        }
    }

    struct PanickingDescriptorPlugin;

    impl SpitiRustPlugin for PanickingDescriptorPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            panic!("boom in descriptor")
        }
    }

    fn test_local_notes_with_plugins(
        plugins: Vec<Arc<dyn SpitiRustPlugin>>,
    ) -> (tempfile::TempDir, LocalNotes) {
        let dir = tempfile::tempdir().expect("tempdir");
        let store = Arc::new(Mutex::new(
            CheckpointStore::open(&dir.path().join("notes.sqlite")).expect("open store"),
        ));
        let notes = LocalNotes::from_store(store)
            .expect("from_store")
            .with_plugin_registry(PluginRegistry::new(plugins));
        (dir, notes)
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn mount_editor_owns_creation_and_rejects_repointed_bindings() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![Arc::new(
            spiti_plugin_mosaico::MosaicoPlugin::new(),
        )]);
        let draft = serde_json::json!({"view": "channels", "include_stopped_sessions": false, "selections": {}}).to_string();
        let save = |original, path| {
            notes.save_plugin_mount_options(
                String::new(),
                "mosaico".to_owned(),
                original,
                path,
                draft.clone(),
            )
        };
        let created = save(None, Some("/studio".to_owned())).unwrap();
        assert_eq!(created.mount_path.as_deref(), Some("/studio"));
        assert!(created.source_token.is_some());
        assert!(matches!(
            save(None, Some("/studio".to_owned())),
            Err(FfiPluginError::Conflict { .. })
        ));
        assert_eq!(notes.plugin_mounts().unwrap().len(), 1);

        notes
            .upsert_plugin_mount(FfiMountBinding {
                mount_path: Some("/other-studio".to_owned()),
                ..created.clone()
            })
            .unwrap();
        assert!(matches!(
            save(Some(created), None),
            Err(FfiPluginError::Conflict { .. })
        ));
        assert_eq!(
            notes.plugin_mounts().unwrap()[0].mount_path.as_deref(),
            Some("/other-studio")
        );
    }

    #[test]
    fn checked_mount_edit_preserves_the_active_scope_and_unknown_fields() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![]);
        let root = serde_json::json!({
            "plugins": {
                "mounts": [{"id": "shared", "plugin": "mosaico", "mount_path": "/root-agents"}]
            }
        });
        let mut nested = serde_json::json!({
            "unrelated": {"threshold": 5},
            "plugins": {
                "schema-extension": "retained",
                "mounts": [
                    {"id": "companion", "plugin": "mosaico", "mount_path": "/companion"},
                    {"id": "shared", "plugin": "mosaico", "pattern": "/projects/*/agents",
                     "options": {"include_channels": ["#alpha/news"], "future": {"version": 1}},
                     "binding-extension": {"retain": true}}
                ]
            }
        });
        notes
            .set_path_settings("/".to_string(), Some(root.to_string()))
            .unwrap();
        notes
            .set_path_settings("/projects".to_string(), Some(nested.to_string()))
            .unwrap();
        let original = notes
            .plugin_mounts()
            .unwrap()
            .into_iter()
            .find(|mount| mount.id == "shared")
            .unwrap();
        assert_eq!(original.pattern.as_deref(), Some("/projects/*/agents"));

        let next = serde_json::json!({
            "include_channels": ["#alpha/news"], "exclude_channels": ["#alpha/private"],
            "future": {"version": 1}
        });
        notes
            .update_plugin_mount_options(original.clone(), next.to_string())
            .unwrap();
        nested["plugins"]["mounts"][1]["options"] = next;
        let settings = notes.path_settings().unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&settings["/"]).unwrap(),
            root
        );
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&settings["/projects"]).unwrap(),
            nested
        );

        assert!(matches!(
            notes.update_plugin_mount_options(original.clone(), "{}".to_string()),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), settings);

        let current = notes
            .plugin_mounts()
            .unwrap()
            .into_iter()
            .find(|mount| mount.id == "shared")
            .unwrap();
        let fallback =
            serde_json::json!({"plugins": {"mounts": [nested["plugins"]["mounts"][1].clone()]}});
        notes
            .set_path_settings("/".to_string(), Some(fallback.to_string()))
            .unwrap();
        notes
            .set_path_settings("/projects".to_string(), None)
            .unwrap();
        let with_fallback = notes.path_settings().unwrap();
        assert!(matches!(
            notes.update_plugin_mount_options(current, "{}".to_string()),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), with_fallback);
        notes.remove_plugin_mount("shared".to_string()).unwrap();
        let after_removal = notes.path_settings().unwrap();
        assert!(matches!(
            notes.update_plugin_mount_options(original, "{}".to_string()),
            Err(FfiPluginError::NotFound { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), after_removal);
    }

    #[test]
    fn panicking_path_provider_and_queries_return_structured_errors_without_crashing() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![
            Arc::new(PanickingPlugin),
            Arc::new(PanickingLookupPlugin),
            Arc::new(PanickingDescriptorPlugin),
        ]);
        notes
            .upsert_plugin_mount(FfiMountBinding {
                id: "m-panic".to_string(),
                mount_path: Some("/virtual/panic".to_string()),
                pattern: None,
                plugin_id: "panic-plugin".to_string(),
                options_json: "{}".to_string(),
                source_token: None,
            })
            .expect("upsert mount");

        // resolve_path calls provider.stat -> panic is contained and falls back to `<plugin_id>.resource`.
        let resolved = notes
            .resolve_path("/virtual/panic/item".to_string())
            .expect("resolve_path must not fail on stat panic");
        match resolved {
            FfiResolvedPath::Plugin {
                plugin_id,
                resource_kind,
                ..
            } => {
                assert_eq!(plugin_id, "panic-plugin");
                assert_eq!(resource_kind, "panic-plugin.resource");
            }
            other => panic!("expected FfiResolvedPath::Plugin, got {other:?}"),
        }

        for (label, err) in [
            (
                "list_virtual_children",
                notes
                    .list_virtual_children("/virtual/panic".to_string(), None, 10)
                    .unwrap_err(),
            ),
            (
                "read_virtual_resource",
                notes
                    .read_virtual_resource("/virtual/panic/item".to_string())
                    .unwrap_err(),
            ),
            (
                "invoke_virtual_action",
                notes
                    .invoke_virtual_action(
                        "/virtual/panic/item".to_string(),
                        "act".to_string(),
                        "{}".to_string(),
                    )
                    .unwrap_err(),
            ),
            (
                "poll_virtual_delta",
                notes
                    .poll_virtual_delta("/virtual/panic/item".to_string(), None, 10)
                    .unwrap_err(),
            ),
            (
                "query_plugin",
                notes
                    .query_plugin(
                        "panic-plugin".to_string(),
                        "q".to_string(),
                        "{}".to_string(),
                    )
                    .unwrap_err(),
            ),
            (
                "set_plugin_local_config",
                notes
                    .set_plugin_local_config("panic-plugin".to_string(), "{}".to_string())
                    .unwrap_err(),
            ),
        ] {
            match err {
                FfiPluginError::ProviderFailure { detail } => {
                    assert!(
                        detail.contains("panicked"),
                        "{label}: expected panic detail, got {detail:?}"
                    );
                }
                other => panic!("{label}: expected ProviderFailure, got {other:?}"),
            }
        }

        // Lookup panics are contained cleanly.
        assert!(
            notes
                .plugin_registry()
                .path_provider("panic-lookup")
                .is_none()
        );
        let subs = notes.plugin_registry().hook_subscribers();
        assert_eq!(subs.len(), 1);
        let sub_err = subs[0]
            .1
            .on_note_event(&PluginHookContext {
                group_id: "g".to_string(),
                event: "note.updated".to_string(),
                logical_path: "/note".to_string(),
                properties_json: "{}".to_string(),
                is_local_edit: true,
                is_agent_edit: false,
            })
            .unwrap_err();
        assert!(sub_err.to_string().contains("panicked"));

        let cmd_err = notes.plugin_registry().command_descriptors().unwrap_err();
        assert!(cmd_err.to_string().contains("panicked"));
    }

    #[test]
    fn panicking_note_action_preserves_store_health_and_allows_continued_writes() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![Arc::new(PanickingPlugin)]);
        notes
            .save_note("note.md".to_string(), "# Hello\nInitial body".to_string())
            .expect("create note");

        // 1. Panic before mutation returns ProviderFailure.
        let err_before = notes
            .invoke_plugin_note_action(
                "/note".to_string(),
                "panic-plugin".to_string(),
                "panic-before-write".to_string(),
                "{}".to_string(),
                "tester".to_string(),
                "human".to_string(),
                None,
            )
            .unwrap_err();
        assert!(matches!(
            err_before,
            FfiPluginError::ProviderFailure { ref detail } if detail.contains("boom before write")
        ));

        // 2. Panic after mutating sidecar state returns ProviderFailure without poisoning store lock.
        let err_after = notes
            .invoke_plugin_note_action(
                "/note".to_string(),
                "panic-plugin".to_string(),
                "panic-after-write".to_string(),
                "{}".to_string(),
                "tester".to_string(),
                "human".to_string(),
                None,
            )
            .unwrap_err();
        assert!(matches!(
            err_after,
            FfiPluginError::ProviderFailure { ref detail } if detail.contains("boom after write")
        ));

        // Pre-panic committed sidecar entry is readable and store is completely usable.
        let entries = notes
            .read_plugin_note_entries("/note".to_string(), "panic-plugin".to_string())
            .expect("read sidecar entries after panic");
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].key, "partial");

        // Normal prose note reads and writes continue unaffected.
        notes
            .save_note(
                "note.md".to_string(),
                "# Hello\nEdited after panic".to_string(),
            )
            .expect("save note after panic");
        let all_notes = notes.notes().expect("list notes after panic");
        let saved = all_notes
            .iter()
            .find(|n| n.path == "note.md")
            .expect("note.md must still exist");
        assert_eq!(saved.markdown, "# Hello\nEdited after panic");

        // Subsequent healthy plugin note action succeeds cleanly.
        let ok = notes
            .invoke_plugin_note_action(
                "/note".to_string(),
                "panic-plugin".to_string(),
                "ok-write".to_string(),
                r#"{"ok":true}"#.to_string(),
                "tester".to_string(),
                "human".to_string(),
                None,
            )
            .expect("subsequent healthy action must succeed");
        assert!(ok.ok);
        assert!(ok.did_mutate);
        let entries_after = notes
            .read_plugin_note_entries("/note".to_string(), "panic-plugin".to_string())
            .expect("read entries after healthy write");
        assert_eq!(entries_after.len(), 2);
    }
}
