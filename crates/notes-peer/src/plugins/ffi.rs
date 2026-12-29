//! Typed UniFFI surface for the Spiti+ plugin host on `LocalNotes`.
//!
//! All `PathProvider` I/O executes strictly OUTSIDE `LocalNotes.store` mutex.

use std::collections::{BTreeMap, BTreeSet, HashMap};

use spiti_plugin_api::{
    ArtifactPayload, JsonObject, NodeCapabilities, PluginCapabilities, PluginDescriptor,
    PluginError, PluginNoteActionContext, ProviderAction, ProviderActionResult, StatusTone,
};

use crate::checkpoint::CheckpointStore;
use crate::ffi::LocalNotes;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::path_scope::PathScope;
use crate::plugins::config::{
    MountBinding, MountMatcher, MountOptionsUpdate, active_mount_scope, parse_exact_mount_path,
    parse_group_mounts, parse_group_mounts_from_map, parse_group_plugin_settings,
    remove_mount_in_root_map, set_plugin_settings_in_root_map,
    update_mount_options_in_settings_map, upsert_mount_in_root_map,
};
use crate::plugins::note_data::LoroPluginNoteStore;
use crate::plugins::router::{MountPointNode, NamespaceRouter, ResolvedPath};
use crate::property_schema::FfiPropertyType;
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
pub struct FfiPluginPropertyDescriptor {
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub property_type: FfiPropertyType,
    pub live_only: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginNoteProperty {
    pub storage_path: String,
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub value: String,
    pub property_type: FfiPropertyType,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginNoteActionResult {
    pub payload_json: String,
    pub did_mutate: bool,
    pub updated_properties: Vec<FfiPluginNoteProperty>,
}

/// Rust-internal parsed result of `LocalNotes::invoke_plugin_note_action_internal`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteActionExecutionResult {
    pub payload: serde_json::Value,
    pub did_mutate: bool,
    pub updated_properties: Vec<FfiPluginNoteProperty>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginSyncNote {
    pub logical_path: String,
    pub storage_path: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginSyncDelta {
    pub full_refresh: bool,
    pub changed_notes: Vec<FfiPluginSyncNote>,
    pub updated_properties: Vec<FfiPluginNoteProperty>,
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
        let options_json = b
            .options
            .to_json_string()
            .unwrap_or_else(|_| "{}".to_string());
        Self {
            id: b.id,
            mount_path,
            pattern,
            plugin_id: b.plugin_id,
            options_json,
            source_token: None,
        }
    }
}

impl TryFrom<FfiMountBinding> for MountBinding {
    type Error = FfiPluginError;

    fn try_from(b: FfiMountBinding) -> Result<Self, Self::Error> {
        let options = JsonObject::from_json_str(&b.options_json)?;
        Ok(MountBinding::validated(
            &b.id,
            &b.plugin_id,
            b.mount_path.as_deref(),
            b.pattern.as_deref(),
            options,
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

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiProviderActionResult {
    pub message: Option<String>,
    pub updated_payload: Option<FfiArtifactPayload>,
}

impl From<ProviderActionResult> for FfiProviderActionResult {
    fn from(r: ProviderActionResult) -> Self {
        Self {
            message: r.message,
            updated_payload: r.updated_payload.map(Into::into),
        }
    }
}

fn snapshot_namespace_inputs_for_scope(
    store: &mut crate::checkpoint::CheckpointStore,
    own_scope: PathScope,
) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String, PathScope), FfiPluginError> {
    let settings_map = LocalNotes::path_settings_locked(store, &own_scope).map_err(|e| {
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
    let file_catalog = store
        .file_catalog()
        .map_err(|e| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        })?;
    let paths: Vec<WorkspacePath> = file_catalog
        .winning_claims()
        .map(|e| e.path.clone())
        .collect();
    let group_id = LocalNotes::group_id_locked(store);
    Ok((paths, mounts, group_id, own_scope))
}

fn open_virtual_stream_blocking(
    store: std::sync::Arc<std::sync::Mutex<crate::checkpoint::CheckpointStore>>,
    peer: std::sync::Arc<crate::group_mobile::GroupMobile>,
    plugins: crate::plugins::PluginRegistry,
    logical_path: String,
) -> Result<Box<dyn spiti_plugin_api::PluginRevisionStream>, FfiPluginError> {
    let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
        detail: format!("invalid logical path: {logical_path}"),
    })?;
    let (paths, config, group_id, own_scope) = {
        let mut guard = store.lock().map_err(|_| FfiPluginError::ProviderFailure {
            detail: "could not lock notes store".to_string(),
        })?;
        let own_scope =
            crate::group_mobile::read_own_scope_locked(&guard, Some(peer.endpoint_id())).map_err(
                |e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                },
            )?;
        snapshot_namespace_inputs_for_scope(&mut guard, own_scope)?
    };
    if !own_scope.matches_logical(&lp) {
        return Err(FfiPluginError::NotFound {
            detail: format!("path outside peer path scope: {}", lp.as_str()),
        });
    }
    let resolver = PathResolver::new(&paths);
    let router = NamespaceRouter::new(&resolver, &config, &plugins, group_id);
    let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
    Ok(provider.open_stream(&ctx, &rel_path)?)
}

impl LocalNotes {
    /// Snapshots existing Loro paths + synced plugin mounts + group ID under a single
    /// brief lock, then drops the lock before any provider I/O executes.
    fn snapshot_namespace_inputs(
        &self,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String, PathScope), FfiPluginError> {
        let mut store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        self.namespace_inputs_locked(&mut store)
    }

    fn namespace_inputs_locked(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String, PathScope), FfiPluginError> {
        let own_scope =
            self.own_scope_locked(store)
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
        snapshot_namespace_inputs_for_scope(store, own_scope)
    }

    fn check_unoccupied_mount_path(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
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

    /// Returns synced plugin mounts visible within this peer's `PathScope` paired with their source tokens.
    pub(crate) fn plugin_mounts_internal(
        &self,
    ) -> Result<Vec<(String, MountBinding)>, FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
        let settings = Self::path_settings_locked(&store, &own_scope).map_err(|error| {
            FfiPluginError::ProviderFailure {
                detail: error.to_string(),
            }
        })?;
        let group = Self::group_id_locked(&store);
        let mounts = parse_group_mounts(&settings);
        Ok(mounts
            .into_values()
            .filter(|(_, binding)| match &binding.matcher {
                MountMatcher::Exact(lp) => own_scope.matches_logical(lp),
                MountMatcher::Pattern(pat) => own_scope.matches_mount_pattern(pat),
            })
            .map(|(scope, binding)| (mount_source_token(&group, scope), binding))
            .collect())
    }

    /// Returns parsed synced per-plugin settings objects for this group.
    pub(crate) fn plugin_group_settings_internal(
        &self,
    ) -> Result<BTreeMap<String, JsonObject>, FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let own_scope =
            self.own_scope_locked(&store)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
        let settings = Self::path_settings_locked(&store, &own_scope).map_err(|error| {
            FfiPluginError::ProviderFailure {
                detail: error.to_string(),
            }
        })?;
        Ok(parse_group_plugin_settings(&settings))
    }

    /// Replaces options only if the active binding still matches the caller's snapshot.
    fn update_plugin_mount_options(
        &self,
        expected: &MountBinding,
        source_token: Option<&str>,
        options: &JsonObject,
    ) -> Result<(), FfiPluginError> {
        let store_failure = |e: crate::ffi::WorkspaceError| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        };
        let missing = || FfiPluginError::NotFound {
            detail: "This mount is no longer available.".to_string(),
        };
        let conflict = || FfiPluginError::Conflict {
            detail: "This mount changed. Reopen it before saving.".to_string(),
        };
        self.mutate_settings_map(
            store_failure,
            |store| {
                let own_scope =
                    self.own_scope_locked(store)
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let scopes =
                    Self::path_settings_locked(store, &own_scope).map_err(store_failure)?;
                let scope = active_mount_scope(&scopes, &expected.id).ok_or_else(missing)?;
                let current_token = mount_source_token(&Self::group_id_locked(store), &scope);
                if source_token != Some(current_token.as_str()) {
                    return Err(conflict());
                }
                Ok(scope)
            },
            |existing| match update_mount_options_in_settings_map(existing, expected, options)? {
                MountOptionsUpdate::Applied => Ok(()),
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
        Ok(self
            .plugin_mounts_internal()?
            .into_iter()
            .map(|(source_token, binding)| {
                let mut ffi = FfiMountBinding::from(binding);
                ffi.source_token = Some(source_token);
                ffi
            })
            .collect())
    }

    /// Returns all synced per-plugin settings JSON objects for this group.
    pub fn plugin_group_settings(&self) -> Result<HashMap<String, String>, FfiPluginError> {
        let parsed = self.plugin_group_settings_internal()?;
        let mut out = HashMap::with_capacity(parsed.len());
        for (plugin_id, obj) in parsed {
            let json = obj
                .to_json_string()
                .map_err(|e| FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })?;
            out.insert(plugin_id, json);
        }
        Ok(out)
    }

    pub fn set_plugin_group_settings_json(
        &self,
        plugin_id: String,
        settings_json: String,
    ) -> Result<(), FfiPluginError> {
        let parsed = if settings_json.trim().is_empty() {
            None
        } else {
            Some(JsonObject::from_json_str(&settings_json)?)
        };
        self.mutate_root_settings_map(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                Ok(set_plugin_settings_in_root_map(
                    existing, &plugin_id, parsed,
                )?)
            },
        )
    }

    pub fn upsert_plugin_mount(&self, mount: FfiMountBinding) -> Result<(), FfiPluginError> {
        let binding = MountBinding::try_from(mount)?;
        self.mutate_root_settings_map(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| Ok(upsert_mount_in_root_map(existing, &binding)?),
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
        let original_parsed = match original {
            Some(orig) => {
                let source_token = orig.source_token.clone();
                let binding = MountBinding::try_from(orig)?;
                Some((source_token, binding))
            }
            None => None,
        };
        let (mut source_token, mut current) = match original_parsed.as_ref() {
            Some((orig_token, orig_binding)) => {
                let (active_token, active) = self
                    .plugin_mounts_internal()?
                    .into_iter()
                    .find(|(_, mount)| mount.plugin_id == plugin_id && mount.id == orig_binding.id)
                    .ok_or_else(|| FfiPluginError::NotFound {
                        detail: "This mount is no longer available.".to_owned(),
                    })?;
                if orig_token.as_deref() != Some(active_token.as_str())
                    || active.matcher != orig_binding.matcher
                {
                    return Err(FfiPluginError::Conflict {
                        detail: "This mount changed. Reopen it before saving.".to_owned(),
                    });
                }
                (Some(active_token), active)
            }
            None => {
                let logical_path = parse_exact_mount_path(&canonical_plugin_mount_path(
                    path.unwrap_or_default(),
                    None,
                )?)?;
                let binding = MountBinding::validated(
                    &uuid::Uuid::new_v4().to_string(),
                    &plugin_id,
                    Some(logical_path.as_str()),
                    None,
                    JsonObject::empty(),
                )?;
                (None, binding)
            }
        };

        let empty_original = JsonObject::empty();
        let original_options = original_parsed
            .as_ref()
            .map_or(&empty_original, |(_, binding)| &binding.options);
        let patched_options = self.plugin_registry().patch_mount_options(
            &current.plugin_id,
            original_options,
            &current.options,
            &edits_json,
        )?;

        if original_parsed.is_some() {
            self.update_plugin_mount_options(&current, source_token.as_deref(), &patched_options)?;
        } else {
            let mut created = current.clone();
            created.options = patched_options.clone();
            let MountMatcher::Exact(logical_path) = &created.matcher else {
                return Err(FfiPluginError::InvalidConfig {
                    detail: "A new mount requires an exact path.".to_owned(),
                });
            };
            self.mutate_settings_map(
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
                |existing| Ok(upsert_mount_in_root_map(existing, &created)?),
            )?;
            source_token = Some(mount_source_token(
                &expected_group_id.to_ascii_lowercase(),
                "/",
            ));
        }
        current.options = patched_options;
        let mut ffi = FfiMountBinding::from(current);
        ffi.source_token = source_token;
        Ok(ffi)
    }

    pub fn remove_plugin_mount(&self, mount_id: String) -> Result<(), FfiPluginError> {
        self.mutate_root_settings_map(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                remove_mount_in_root_map(existing, &mount_id);
                Ok(())
            },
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
                options,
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
                    options,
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

    /// Returns descriptors for all note properties owned by compiled plugins.
    pub fn plugin_owned_property_descriptors(&self) -> Vec<FfiPluginPropertyDescriptor> {
        self.plugin_registry()
            .owned_property_descriptors()
            .iter()
            .map(|(plugin_id, desc)| FfiPluginPropertyDescriptor {
                plugin_id: plugin_id.clone(),
                key: crate::property_schema::normalize_property_key_str(desc.key),
                label: desc.label.to_string(),
                property_type: desc.kind.into(),
                live_only: desc.live_only,
            })
            .collect()
    }

    /// Returns all persisted plugin-owned note properties across active notes in this group
    /// for compiled plugins, backed directly by SQLite `search_property`.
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
        let file_catalog = store
            .file_catalog()
            .map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let indexed = store
            .read_all_indexed_plugin_properties(false)
            .map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let registry = self.plugin_registry();
        let mut out = Vec::with_capacity(indexed.len());
        for prop in indexed {
            if !own_scope.is_unrestricted() {
                let Ok(wp) = WorkspacePath::parse(&prop.storage_path) else {
                    continue;
                };
                if !own_scope.matches_workspace_path(&wp, file_catalog.resolver()) {
                    continue;
                }
            }
            let Some(desc) = registry.property_descriptor(&prop.plugin_id, &prop.key) else {
                continue;
            };
            out.push(FfiPluginNoteProperty {
                storage_path: prop.storage_path,
                plugin_id: prop.plugin_id,
                key: prop.key,
                label: desc.label.to_string(),
                value: prop.value,
                property_type: desc.kind.into(),
            });
        }
        Ok(out)
    }

    /// Drains foreign plugin sidecar changes since the last drain on this `LocalNotes` handle.
    ///
    /// Own-origin commits (stamped via `LoroPluginNoteStore::with_local_origin`) are skipped
    /// in O(1) without touching SQLite or `file_catalog()`. Foreign or un-suppressed changes
    /// are resolved in a single `file_catalog()` pass and filtered through `own_scope`.
    pub fn drain_plugin_data_changes(&self) -> Result<FfiPluginSyncDelta, FfiPluginError> {
        let mut last_seq =
            self.last_drained_plugin_seq()
                .lock()
                .map_err(|_| FfiPluginError::ProviderFailure {
                    detail: "plugin change sequence lock poisoned".to_string(),
                })?;
        let own_origin = Some(self.origin_id());
        match self.plugin_changes().since(*last_seq) {
            crate::checkpoint::RingDelta::Entries { next_seq, entries } => {
                let mut seen_ids = std::collections::HashSet::new();
                let mut foreign_note_ids = Vec::new();
                for entry in entries {
                    if entry.local_origin == own_origin {
                        continue;
                    }
                    if seen_ids.insert(entry.note_id) {
                        foreign_note_ids.push(entry.note_id);
                    }
                }
                if foreign_note_ids.is_empty() {
                    *last_seq = next_seq;
                    return Ok(FfiPluginSyncDelta {
                        full_refresh: false,
                        changed_notes: Vec::new(),
                        updated_properties: Vec::new(),
                    });
                }

                let mut store = self
                    .store_lock()
                    .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
                let own_scope =
                    self.own_scope_locked(&store)
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let file_catalog =
                    store
                        .file_catalog()
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let resolver = file_catalog.resolver();
                let mut changed_notes = Vec::with_capacity(foreign_note_ids.len());
                let mut rooms = Vec::with_capacity(foreign_note_ids.len());
                for note_id in foreign_note_ids {
                    let storage_path = file_catalog
                        .winning_claim_for(note_id)
                        .filter(|entry| entry.document == note_id)
                        .map(|entry| &entry.path)
                        .or_else(|| file_catalog.draft_for(note_id).map(|draft| &draft.path));
                    let Some(storage_path) = storage_path else {
                        continue;
                    };
                    if !own_scope.matches_workspace_path(storage_path, resolver) {
                        continue;
                    }
                    let logical_path = resolver
                        .logical_for_storage(storage_path)
                        .as_str()
                        .to_string();
                    changed_notes.push(FfiPluginSyncNote {
                        logical_path,
                        storage_path: storage_path.as_str().to_string(),
                    });
                    rooms.push(crate::workspace::note_room(note_id));
                }

                let updated_properties = if rooms.is_empty() {
                    Vec::new()
                } else {
                    let room_refs: Vec<&str> = rooms.iter().map(String::as_str).collect();
                    let indexed = store
                        .read_indexed_plugin_properties_for_rooms(&room_refs, false)
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                    let registry = self.plugin_registry();
                    indexed
                        .into_iter()
                        .filter_map(|prop| {
                            let desc = registry.property_descriptor(&prop.plugin_id, &prop.key)?;
                            Some(FfiPluginNoteProperty {
                                storage_path: prop.storage_path,
                                plugin_id: prop.plugin_id,
                                key: prop.key,
                                label: desc.label.to_string(),
                                value: prop.value,
                                property_type: desc.kind.into(),
                            })
                        })
                        .collect()
                };

                *last_seq = next_seq;
                Ok(FfiPluginSyncDelta {
                    full_refresh: false,
                    changed_notes,
                    updated_properties,
                })
            }
            crate::checkpoint::RingDelta::Overflow { next_seq } => {
                let mut store = self
                    .store_lock()
                    .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
                let own_scope =
                    self.own_scope_locked(&store)
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let file_catalog =
                    store
                        .file_catalog()
                        .map_err(|e| FfiPluginError::ProviderFailure {
                            detail: e.to_string(),
                        })?;
                let indexed = store
                    .read_all_indexed_plugin_properties(true)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        detail: e.to_string(),
                    })?;
                let registry = self.plugin_registry();
                let mut updated_properties = Vec::with_capacity(indexed.len());
                for prop in indexed {
                    if !own_scope.is_unrestricted() {
                        let Ok(wp) = WorkspacePath::parse(&prop.storage_path) else {
                            continue;
                        };
                        if !own_scope.matches_workspace_path(&wp, file_catalog.resolver()) {
                            continue;
                        }
                    }
                    let Some(desc) = registry.property_descriptor(&prop.plugin_id, &prop.key)
                    else {
                        continue;
                    };
                    updated_properties.push(FfiPluginNoteProperty {
                        storage_path: prop.storage_path,
                        plugin_id: prop.plugin_id,
                        key: prop.key,
                        label: desc.label.to_string(),
                        value: prop.value,
                        property_type: desc.kind.into(),
                    });
                }

                *last_seq = next_seq;
                Ok(FfiPluginSyncDelta {
                    full_refresh: true,
                    changed_notes: Vec::new(),
                    updated_properties,
                })
            }
        }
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
        let payload: serde_json::Value = if payload_json.trim().is_empty() {
            serde_json::Value::Object(serde_json::Map::new())
        } else {
            serde_json::from_str(&payload_json).map_err(|e| FfiPluginError::InvalidAction {
                detail: format!("invalid payload_json: {e}"),
            })?
        };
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
        let result = self.execute_plugin_note_action(
            &logical_path,
            &plugin_id,
            &action_id,
            payload,
            author,
            role,
            invocation_context,
        )?;
        let payload_json = serde_json::to_string(&result.payload).map_err(|e| {
            FfiPluginError::ProviderFailure {
                detail: format!("failed to serialize note action result: {e}"),
            }
        })?;
        Ok(FfiPluginNoteActionResult {
            payload_json,
            did_mutate: result.did_mutate,
            updated_properties: result.updated_properties,
        })
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    /// Subscribes to a compiled plugin's live revision stream (such as
    /// `"session_roster"` or `"conversation"`), pushing revisions to `observer` until cancelled.
    pub async fn subscribe_plugin_stream(
        &self,
        plugin_id: String,
        stream_id: String,
        params_json: String,
        observer: std::sync::Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Result<std::sync::Arc<crate::subscription::StreamSubscription>, FfiPluginError> {
        let registry = self.plugin_registry().clone();
        let stream = tokio::task::spawn_blocking(move || {
            registry.open_stream(&plugin_id, &stream_id, &params_json)
        })
        .await
        .map_err(|e| FfiPluginError::ProviderFailure {
            detail: format!("plugin stream setup task failed: {e}"),
        })??;
        Ok(crate::subscription::spawn_plugin_stream_subscription(
            stream, observer,
        ))
    }

    /// Subscribes to a virtual path's live revision stream, pushing revisions to
    /// `observer` until cancelled or the stream closes.
    pub async fn subscribe_virtual_stream(
        &self,
        logical_path: String,
        observer: std::sync::Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Result<std::sync::Arc<crate::subscription::StreamSubscription>, FfiPluginError> {
        let store = self.store_arc();
        let peer = self.peer_arc();
        let plugins = self.plugin_registry().clone();
        let stream = tokio::task::spawn_blocking(move || {
            open_virtual_stream_blocking(store, peer, plugins, logical_path)
        })
        .await
        .map_err(|e| FfiPluginError::ProviderFailure {
            detail: format!("virtual stream setup task failed: {e}"),
        })??;
        Ok(crate::subscription::spawn_plugin_stream_subscription(
            stream, observer,
        ))
    }
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct NoteActionBinding {
    workspace: String,
    endpoint: String,
    document: uuid::Uuid,
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct BoundNoteAction {
    binding: Option<NoteActionBinding>,
    incarnation: Option<uuid::Uuid>,
    attempt: Option<uuid::Uuid>,
    payload: serde_json::Value,
}

fn unavailable_note() -> PluginError {
    PluginError::CapabilityDenied("the note is unavailable".into())
}

fn admit_note_action(
    store: &mut CheckpointStore,
    document: uuid::Uuid,
    endpoint: iroh::EndpointId,
) -> Result<(NoteActionBinding, String, String), PluginError> {
    let storage = store
        .live_claim_path(document)
        .map_err(|_| unavailable_note())?
        .ok_or_else(unavailable_note)?;
    let route = crate::logical_path::PathResolver::canonical_logical_path(&storage);
    let group =
        match crate::group_mobile::GroupMobile::people(store).map_err(|_| unavailable_note())? {
            Some(people) => {
                if !people.is_active_peer(&endpoint)
                    || !people.peer_scope(&endpoint).matches_logical(&route)
                {
                    return Err(unavailable_note());
                }
                people.group.id.to_string()
            }
            None if store
                .setting("has-group-roster")
                .map_err(|_| unavailable_note())?
                .is_some() =>
            {
                return Err(unavailable_note());
            }
            None => String::new(),
        };
    let workspace = if group.is_empty() {
        format!("local:{}", store.author())
    } else {
        group.clone()
    };
    Ok((
        NoteActionBinding {
            workspace,
            endpoint: endpoint.to_string(),
            document,
        },
        route.as_str().to_owned(),
        group,
    ))
}

impl LocalNotes {
    /// Rust-internal parsed variant of `invoke_plugin_note_action` taking a parsed
    /// `serde_json::Value` payload and returning a parsed `NoteActionExecutionResult`.
    #[allow(clippy::too_many_arguments)]
    pub fn invoke_plugin_note_action_internal(
        &self,
        logical_path: &str,
        plugin_id: &str,
        action_id: &str,
        payload: serde_json::Value,
        author: String,
        role: String,
        invocation_context: Option<spiti_plugin_api::CommandInvocationContext>,
    ) -> Result<NoteActionExecutionResult, FfiPluginError> {
        self.execute_plugin_note_action(
            logical_path,
            plugin_id,
            action_id,
            payload,
            author,
            role,
            invocation_context,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn execute_plugin_note_action(
        &self,
        logical_path: &str,
        plugin_id: &str,
        action_id: &str,
        mut payload: serde_json::Value,
        author: String,
        role: String,
        invocation_context: Option<spiti_plugin_api::CommandInvocationContext>,
    ) -> Result<NoteActionExecutionResult, FfiPluginError> {
        let host_request = payload
            .as_object_mut()
            .and_then(|object| object.remove("_spiti_note_action"))
            .map(serde_json::from_value::<BoundNoteAction>)
            .transpose()
            .map_err(|error| PluginError::InvalidAction(error.to_string()))?;
        let endpoint = self.peer_arc().endpoint_id();
        let (note_id, canonical_path, group_id, binding, incarnation) =
            if let Some(request) = &host_request {
                let note_id = if let Some(binding) = &request.binding {
                    binding.document
                } else {
                    self.resolve_note_for_plugin_action(logical_path, true)
                        .map_err(|_| unavailable_note())?
                        .0
                };
                let mut store = self.store_lock().map_err(|_| unavailable_note())?;
                let (binding, route, group) = admit_note_action(&mut store, note_id, endpoint)?;
                if request
                    .binding
                    .as_ref()
                    .is_some_and(|expected| *expected != binding)
                {
                    return Err(unavailable_note().into());
                }
                (
                    note_id,
                    route,
                    group,
                    Some(binding),
                    Some(store.incarnation()),
                )
            } else {
                let (note_id, route, group) =
                    self.resolve_note_for_plugin_action(logical_path, true)?;
                (note_id, route, group, None, None)
            };
        let follows_document = host_request
            .as_ref()
            .is_some_and(|request| request.binding.is_some());
        let attempt = if let Some(request) = host_request {
            payload = request.payload;
            match (request.attempt, request.incarnation, request.binding) {
                (Some(id), Some(incarnation), Some(binding)) => {
                    Some(super::note_data::NoteActionAttempt {
                        incarnation,
                        identity: serde_json::json!([binding.workspace, binding.endpoint, id])
                            .to_string(),
                        request: serde_json::json!([plugin_id, action_id, payload]),
                    })
                }
                (None, None, _) => None,
                _ => return Err(unavailable_note().into()),
            }
        } else {
            None
        };
        let commit_message = if role.eq_ignore_ascii_case("agent") && !author.trim().is_empty() {
            Some(crate::history::format_agent_session_message(&author, None))
        } else {
            None
        };
        let note_store =
            LoroPluginNoteStore::new(self.store_mutex(), note_id, canonical_path.clone())
                .with_commit_message(commit_message)
                .with_local_origin(self.origin_id())
                .with_attempt(attempt)
                .with_action_admission(plugin_id, |store| {
                    let current_endpoint = self.peer_arc().endpoint_id();
                    let (current, route, group) =
                        admit_note_action(store, note_id, current_endpoint)?;
                    if group != group_id
                        || current_endpoint != endpoint
                        || binding
                            .as_ref()
                            .is_some_and(|expected| *expected != current)
                        || (!follows_document && route != canonical_path)
                    {
                        return Err(unavailable_note());
                    }
                    Ok(())
                });
        let group_settings = self.plugin_group_settings_internal()?.remove(plugin_id);
        let ctx = PluginNoteActionContext {
            group_id: group_id.clone(),
            logical_path: canonical_path.clone(),
            author,
            role,
            group_settings,
            invocation_context,
        };
        let action_result = self.plugin_registry().invoke_note_action(
            plugin_id,
            &ctx,
            &note_store,
            action_id,
            &payload,
        );
        let did_mutate = note_store.did_mutate();
        let bound = binding.is_some();
        if did_mutate && bound {
            // The committed attempt already appended an unsuppressed journal entry.
            // Wake the workspace before property readback or response serialization.
            self.notify_local_plugin_data_changed();
            self.nudge_sync();
        }
        let response = (|| {
            let payload = action_result?;
            let updated_properties = if did_mutate {
                let note_room = crate::workspace::note_room(note_id);
                let mut store = self
                    .store_lock()
                    .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
                let indexed = store
                    .read_indexed_plugin_properties_for_rooms(&[note_room.as_str()], false)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        detail: e.to_string(),
                    })?;
                let registry = self.plugin_registry();
                indexed
                    .into_iter()
                    .filter_map(|prop| {
                        let desc = registry.property_descriptor(&prop.plugin_id, &prop.key)?;
                        Some(FfiPluginNoteProperty {
                            storage_path: prop.storage_path,
                            plugin_id: prop.plugin_id,
                            key: prop.key,
                            label: desc.label.to_string(),
                            value: prop.value,
                            property_type: desc.kind.into(),
                        })
                    })
                    .collect()
            } else {
                Vec::new()
            };
            let payload = if let Some(binding) = &binding {
                let mut store = self.store_lock().map_err(|_| unavailable_note())?;
                let (current, path, _) =
                    admit_note_action(&mut store, note_id, self.peer_arc().endpoint_id())?;
                if current != *binding || (!follows_document && path != canonical_path) {
                    return Err(unavailable_note().into());
                }
                serde_json::json!({
                    "binding": binding,
                    "incarnation": incarnation,
                    "path": path,
                    "result": payload,
                })
            } else {
                note_store.revalidate_action_admission()?;
                payload
            };
            Ok(NoteActionExecutionResult {
                payload,
                did_mutate,
                updated_properties,
            })
        })();
        if did_mutate && !bound {
            if response.is_err()
                && let Ok(store) = self.store_lock()
            {
                store.record_unsuppressed_plugin_change(note_id);
            }
            self.notify_local_plugin_data_changed();
            self.nudge_sync();
        }
        response
    }

    fn resolve_note_for_plugin_action(
        &self,
        logical_path: &str,
        for_mutation: bool,
    ) -> Result<(uuid::Uuid, String, String), FfiPluginError> {
        let lp = LogicalPath::parse(logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let mut store = self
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
        let file_catalog = store
            .file_catalog()
            .map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let resolver = file_catalog.resolver();
        let storage_path =
            resolver
                .resolve_existing(&lp)
                .ok_or_else(|| FfiPluginError::NotFound {
                    detail: format!("note not found: {}", lp.as_str()),
                })?;
        let entry = file_catalog
            .winning_claim_at(&storage_path)
            .ok_or_else(|| FfiPluginError::NotFound {
                detail: format!("note catalog entry missing: {}", lp.as_str()),
            })?;
        let canonical_logical = resolver
            .logical_for_storage(&entry.path)
            .as_str()
            .to_string();
        Ok((entry.document, canonical_logical, group_id))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use spiti_plugin_api::{
        PathProvider, PluginActionDescriptor, PluginCapabilities, PluginDescriptor, PluginError,
        PluginHookContext, PluginHookSubscriber, PluginNoteActionContext, PluginNoteStore,
        PluginRevisionStream, ProviderAction, ProviderActionResult, ProviderContext,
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

        fn open_stream(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
        ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
            panic!("boom in open_stream")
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
            payload: &serde_json::Value,
        ) -> Result<serde_json::Value, PluginError> {
            match action_id {
                "panic-before-write" => panic!("boom before write"),
                "panic-after-write" => {
                    store.upsert_entry("panic-plugin", "partial", r#"{"step":"committed"}"#)?;
                    panic!("boom after write")
                }
                "ok-write" => {
                    store.upsert_entry("panic-plugin", "healthy", &payload.to_string())?;
                    Ok(serde_json::json!({"status": "ok"}))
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
        let original_binding = MountBinding::try_from(original.clone()).unwrap();
        let next_obj = JsonObject::from_value(next.clone()).unwrap();
        notes
            .update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &next_obj,
            )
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
            notes.update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &JsonObject::empty(),
            ),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), settings);

        let current = notes
            .plugin_mounts()
            .unwrap()
            .into_iter()
            .find(|mount| mount.id == "shared")
            .unwrap();
        let current_binding = MountBinding::try_from(current.clone()).unwrap();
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
            notes.update_plugin_mount_options(
                &current_binding,
                current.source_token.as_deref(),
                &JsonObject::empty(),
            ),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), with_fallback);
        notes.remove_plugin_mount("shared".to_string()).unwrap();
        let after_removal = notes.path_settings().unwrap();
        assert!(matches!(
            notes.update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &JsonObject::empty(),
            ),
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
                properties: BTreeMap::new(),
                is_local_edit: true,
                is_agent_edit: false,
            })
            .unwrap_err();
        assert!(sub_err.to_string().contains("panicked"));

        let cmd_err = notes.plugin_registry().command_descriptors().unwrap_err();
        assert!(cmd_err.to_string().contains("panicked"));
    }

    #[tokio::test]
    async fn subscribe_virtual_stream_contains_panics_in_open_initial_and_next() {
        use std::future::Future;
        use std::pin::Pin;
        use std::time::Duration;
        use tokio::sync::Notify;

        use crate::subscription::{RevisionObserver, StreamCloseReason};

        #[derive(Clone, Copy)]
        enum PanicStage {
            Initial,
            Next,
        }

        struct PanickingStream {
            stage: PanicStage,
        }

        impl PluginRevisionStream for PanickingStream {
            fn initial_revision(&mut self) -> Result<Option<u64>, PluginError> {
                match self.stage {
                    PanicStage::Initial => panic!("boom in initial_revision"),
                    PanicStage::Next => Ok(Some(1)),
                }
            }

            fn next_revision<'a>(
                &'a mut self,
            ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>>
            {
                Box::pin(async move { panic!("boom in next_revision") })
            }
        }

        struct StreamPanicProvider;

        impl PathProvider for StreamPanicProvider {
            fn provider_id(&self) -> &'static str {
                "stream-panic"
            }

            fn list_children(
                &self,
                _ctx: &ProviderContext,
                _rel_path: &str,
                _cursor: Option<&str>,
                _limit: usize,
            ) -> Result<VirtualPage, PluginError> {
                Ok(VirtualPage {
                    nodes: Vec::new(),
                    next_cursor: None,
                })
            }

            fn stat(
                &self,
                _ctx: &ProviderContext,
                rel_path: &str,
            ) -> Result<VirtualNode, PluginError> {
                Ok(VirtualNode {
                    rel_path: rel_path.to_string(),
                    title: rel_path.to_string(),
                    resource_kind: "test.stream".to_string(),
                    is_container: false,
                    icon: None,
                    badge_text: None,
                    status_tone: None,
                })
            }

            fn read(
                &self,
                _ctx: &ProviderContext,
                _rel_path: &str,
            ) -> Result<ArtifactPayload, PluginError> {
                Err(PluginError::NotFound("unused".to_string()))
            }

            fn open_stream(
                &self,
                _ctx: &ProviderContext,
                rel_path: &str,
            ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
                match rel_path {
                    "open" => panic!("boom in open_stream"),
                    "initial" => Ok(Box::new(PanickingStream {
                        stage: PanicStage::Initial,
                    })),
                    "next" => Ok(Box::new(PanickingStream {
                        stage: PanicStage::Next,
                    })),
                    other => Err(PluginError::NotFound(other.to_string())),
                }
            }

            fn invoke(
                &self,
                _ctx: &ProviderContext,
                _rel_path: &str,
                action: ProviderAction,
            ) -> Result<ProviderActionResult, PluginError> {
                Err(PluginError::InvalidAction(action.action_id))
            }
        }

        struct StreamPanicPlugin;

        impl SpitiRustPlugin for StreamPanicPlugin {
            fn descriptor(&self) -> PluginDescriptor {
                PluginDescriptor {
                    id: "stream-panic",
                    display_name: "Stream Panic",
                    capabilities: PluginCapabilities {
                        provides_paths: true,
                        supports_write_back: false,
                        provides_hooks: false,
                        provides_note_actions: false,
                    },
                }
            }

            fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
                Some(Arc::new(StreamPanicProvider))
            }
        }

        #[derive(Default)]
        struct RecordingObserver {
            revisions: Mutex<Vec<u64>>,
            closed: Mutex<Option<StreamCloseReason>>,
            notified: Notify,
        }

        impl RevisionObserver for RecordingObserver {
            fn on_revision(&self, revision: u64) {
                self.revisions.lock().unwrap().push(revision);
                self.notified.notify_waiters();
            }

            fn on_closed(&self, reason: StreamCloseReason) {
                *self.closed.lock().unwrap() = Some(reason);
                self.notified.notify_waiters();
            }
        }

        let (_dir, notes) = test_local_notes_with_plugins(vec![Arc::new(StreamPanicPlugin)]);
        notes
            .upsert_plugin_mount(FfiMountBinding {
                id: "m-stream-panic".to_string(),
                mount_path: Some("/virtual/stream-panic".to_string()),
                pattern: None,
                plugin_id: "stream-panic".to_string(),
                options_json: "{}".to_string(),
                source_token: None,
            })
            .expect("upsert mount");

        let obs_open = Arc::new(RecordingObserver::default());
        let open_err = match notes
            .subscribe_virtual_stream(
                "/virtual/stream-panic/open".to_string(),
                Arc::clone(&obs_open) as Arc<dyn RevisionObserver>,
            )
            .await
        {
            Ok(_) => panic!("expected open_stream panic to return ProviderFailure"),
            Err(err) => err,
        };
        assert!(matches!(
            open_err,
            FfiPluginError::ProviderFailure { ref detail } if detail.contains("boom in open_stream")
        ));

        let obs_initial = Arc::new(RecordingObserver::default());
        let _sub_initial = notes
            .subscribe_virtual_stream(
                "/virtual/stream-panic/initial".to_string(),
                Arc::clone(&obs_initial) as Arc<dyn RevisionObserver>,
            )
            .await
            .expect("initial_revision panic should close stream rather than fail open");
        tokio::time::timeout(Duration::from_secs(2), async {
            while obs_initial.closed.lock().unwrap().is_none() {
                obs_initial.notified.notified().await;
            }
        })
        .await
        .expect("initial_revision panic should deliver on_closed");
        assert!(matches!(
            obs_initial.closed.lock().unwrap().as_ref(),
            Some(StreamCloseReason::Failed { detail }) if detail.contains("boom in initial_revision")
        ));

        let obs_next = Arc::new(RecordingObserver::default());
        let _sub_next = notes
            .subscribe_virtual_stream(
                "/virtual/stream-panic/next".to_string(),
                Arc::clone(&obs_next) as Arc<dyn RevisionObserver>,
            )
            .await
            .expect("next_revision panic should close stream rather than fail open");
        tokio::time::timeout(Duration::from_secs(2), async {
            while obs_next.closed.lock().unwrap().is_none() {
                obs_next.notified.notified().await;
            }
        })
        .await
        .expect("next_revision panic should deliver on_closed");
        assert_eq!(*obs_next.revisions.lock().unwrap(), vec![1]);
        assert!(matches!(
            obs_next.closed.lock().unwrap().as_ref(),
            Some(StreamCloseReason::Failed { detail }) if detail.contains("boom in next_revision")
        ));
    }

    struct PausedProjection {
        read: std::sync::Barrier,
        resume: std::sync::Barrier,
    }

    impl SpitiRustPlugin for PausedProjection {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "paused-projection",
                display_name: "Paused projection",
                capabilities: PluginCapabilities {
                    provides_note_actions: true,
                    ..PluginCapabilities::default()
                },
            }
        }

        fn invoke_note_action(
            &self,
            ctx: &PluginNoteActionContext,
            store: &dyn PluginNoteStore,
            action_id: &str,
            _payload: &serde_json::Value,
        ) -> Result<serde_json::Value, PluginError> {
            if action_id == "commit" {
                store.apply_conditional_patch("paused-projection", &|_| {
                    Ok((
                        spiti_plugin_api::PluginNotePatch {
                            upserts: vec![spiti_plugin_api::PluginNoteEntry {
                                key: "comment".into(),
                                value_json: r#""saved""#.into(),
                            }],
                            deletes: vec![],
                        },
                        serde_json::Value::Null,
                    ))
                })?;
            }
            if ctx.logical_path == "/restricted" {
                self.read.wait();
                self.resume.wait();
            }
            Ok(serde_json::json!({"path": ctx.logical_path}))
        }
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn pad_bound_receipt_replays_and_projection_resolves_only_changed_slots() {
        use serde_json::{Value, json};

        let (_dir, notes) =
            test_local_notes_with_plugins(vec![Arc::new(spiti_plugin_pad::PadPlugin)]);
        notes
            .save_note("note.md".into(), "First passage; second passage.".into())
            .unwrap();
        let invoke = |path: &str, action: &str, payload| {
            notes.invoke_plugin_note_action_internal(
                path,
                "pad",
                action,
                payload,
                "Reviewer".into(),
                "human".into(),
                None,
            )
        };
        let create = |body: &str, start, end| {
            invoke(
                "/note",
                "create",
                json!({
                    "body": body, "utf16_start": start, "utf16_end": end,
                }),
            )
            .unwrap()
            .payload["thread_id"]
                .clone()
        };
        let first = create("First", 0, 5);
        let projection = |basis: Value| {
            invoke(
                "/note",
                "review-projection",
                json!({"_spiti_note_action": {"payload": basis}}),
            )
            .unwrap()
            .payload
        };
        let initial = projection(json!({}));
        let slot_basis = |snapshot: &Value| {
            json!({
                "document": snapshot["binding"]["document"],
                "text_revision": snapshot["result"]["text_revision"],
                "anchors": snapshot["result"]["threads"].as_array().unwrap().iter().map(|thread| {
                    (thread["id"].as_str().unwrap(), thread["anchor"].clone())
                }).collect::<BTreeMap<_, _>>()
            })
        };
        assert_eq!(
            initial["result"]["placements"].as_object().unwrap().len(),
            1
        );
        let request = json!({"_spiti_note_action": {
            "binding": initial["binding"],
            "incarnation": initial["incarnation"],
            "attempt": uuid::Uuid::new_v4(),
            "payload": {"entries": [{"thread_id": first, "body": "One reply"}]}
        }});
        let committed = invoke("/note", "commit-review", request.clone()).unwrap();
        assert!(committed.did_mutate);
        let replayed = invoke("/missing", "commit-review", request.clone()).unwrap();
        assert!(!replayed.did_mutate);
        assert_eq!(committed.payload, replayed.payload);
        let mut changed_request = request.clone();
        changed_request["_spiti_note_action"]["payload"]["entries"][0]["body"] =
            json!("Another reply");
        assert!(invoke("/note", "commit-review", changed_request).is_err());
        let reply_only = projection(slot_basis(&initial));
        assert_eq!(
            reply_only["result"]["placements"]
                .as_object()
                .unwrap()
                .len(),
            0
        );
        assert_eq!(
            reply_only["result"]["threads"][0]["messages"]
                .as_array()
                .unwrap()
                .len(),
            2
        );

        let second = create("Second", 15, 21);
        let changed = projection(slot_basis(&reply_only));
        let placements = changed["result"]["placements"].as_object().unwrap();
        assert_eq!(placements.len(), 1);
        assert!(placements.contains_key(second.as_str().unwrap()));

        notes
            .save_note(
                "note.md".into(),
                "Prefix First passage; second passage.".into(),
            )
            .unwrap();
        let edited = projection(slot_basis(&changed));
        assert_eq!(edited["result"]["placements"].as_object().unwrap().len(), 2);

        let doc = uuid::Uuid::parse_str(initial["binding"]["document"].as_str().unwrap()).unwrap();
        {
            let mut store = notes.store_lock().unwrap();
            let room = crate::workspace::CATALOG_ROOM;
            let checkpoint = store.load(room).unwrap();
            let catalog = crate::workspace::Catalog::load(&checkpoint.document).unwrap();
            catalog
                .move_path(
                    &checkpoint.document,
                    doc,
                    &WorkspacePath::parse("moved.md").unwrap(),
                    None,
                )
                .unwrap();
            store.save(room, &checkpoint).unwrap();
        }
        notes
            .save_note(
                "note.md".into(),
                "Now belongs to a different document.".into(),
            )
            .unwrap();
        let recovered = invoke("/note", "commit-review", request).unwrap();
        assert_eq!(recovered.payload["path"], "/moved");
        assert_eq!(recovered.payload["result"], committed.payload["result"]);
        assert!(!recovered.did_mutate);
        let replacement = projection(json!({}));
        assert_ne!(replacement["binding"], initial["binding"]);
        assert_eq!(replacement["result"]["threads"], json!([]));
    }

    #[test]
    fn in_flight_projection_is_denied_after_scope_changes() {
        let plugin = Arc::new(PausedProjection {
            read: std::sync::Barrier::new(2),
            resume: std::sync::Barrier::new(2),
        });
        let (_dir, notes) = test_local_notes_with_plugins(vec![plugin.clone()]);
        notes
            .create_group("Review".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("restricted.md".into(), "Restricted".into())
            .unwrap();
        notes
            .save_note("allowed.md".into(), "Allowed".into())
            .unwrap();

        let read = |path| {
            notes.invoke_plugin_note_action_internal(
                path,
                "paused-projection",
                "list",
                serde_json::json!({}),
                "Alex".into(),
                "human".into(),
                None,
            )
        };
        std::thread::scope(|scope| {
            let pending = scope.spawn(|| read("/restricted"));
            plugin.read.wait();
            let changed_scope = notes.set_path_scope(vec!["/allowed".into()]);
            plugin.resume.wait();
            changed_scope.unwrap();
            assert!(matches!(
                pending.join().unwrap(),
                Err(FfiPluginError::CapabilityDenied { ref detail }) if detail == "the note is unavailable"
            ));
        });
        let allowed = read("/allowed").unwrap();
        assert_eq!(allowed.payload, serde_json::json!({"path": "/allowed"}));
    }

    #[test]
    fn committed_note_action_withholds_result_after_access_is_revoked() {
        let plugin = Arc::new(PausedProjection {
            read: std::sync::Barrier::new(2),
            resume: std::sync::Barrier::new(2),
        });
        let (_dir, notes) = test_local_notes_with_plugins(vec![plugin.clone()]);
        notes
            .create_group("Review".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("restricted.md".into(), "Restricted".into())
            .unwrap();
        let (note_id, path, _) = notes
            .resolve_note_for_plugin_action("/restricted", false)
            .unwrap();
        std::thread::scope(|scope| {
            let pending = scope.spawn(|| {
                notes.invoke_plugin_note_action_internal(
                    "/restricted",
                    "paused-projection",
                    "commit",
                    serde_json::json!({}),
                    "Alex".into(),
                    "human".into(),
                    None,
                )
            });
            plugin.read.wait();
            let scope_result = notes.set_path_scope(vec!["/allowed".into()]);
            plugin.resume.wait();
            scope_result.unwrap();
            assert!(matches!(
                pending.join().unwrap(),
                Err(FfiPluginError::CapabilityDenied { ref detail }) if detail == "the note is unavailable"
            ));
        });
        let store = LoroPluginNoteStore::new(notes.store_mutex(), note_id, path);
        assert_eq!(
            store
                .read_entry("paused-projection", "comment")
                .unwrap()
                .as_deref(),
            Some(r#""saved""#)
        );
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
        let (note_id, canonical_path, _) = notes
            .resolve_note_for_plugin_action("/note", false)
            .expect("resolve note after panic");
        let note_store = LoroPluginNoteStore::new(notes.store_mutex(), note_id, canonical_path);
        let entries = note_store
            .read_entries("panic-plugin")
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
        assert!(ok.did_mutate);
        let entries_after = note_store
            .read_entries("panic-plugin")
            .expect("read entries after healthy write");
        assert_eq!(entries_after.len(), 2);
    }

    #[test]
    fn resolve_note_for_plugin_action_preserves_canonical_logical_path() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![]);
        notes
            .save_note("Projects/Alpha.md".to_string(), "# Alpha\n".to_string())
            .expect("save note");
        notes
            .save_note("Projects/Beta.md".to_string(), "# Beta\n".to_string())
            .expect("save nested note");

        let (_, canonical_alpha, _) = notes
            .resolve_note_for_plugin_action("/projects/alpha", false)
            .expect("resolve case-folded note");
        assert_eq!(canonical_alpha, "/Projects/Alpha");

        let (_, canonical_beta, _) = notes
            .resolve_note_for_plugin_action("/projects/beta", false)
            .expect("resolve nested note");
        assert_eq!(canonical_beta, "/Projects/Beta");
    }

    struct PropertyTestPlugin;

    impl SpitiRustPlugin for PropertyTestPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "prop-test",
                display_name: "Property Test",
                capabilities: PluginCapabilities {
                    provides_paths: false,
                    supports_write_back: false,
                    provides_hooks: false,
                    provides_note_actions: true,
                },
            }
        }

        fn owned_property_descriptors(&self) -> Vec<spiti_plugin_api::PluginPropertyDescriptor> {
            vec![spiti_plugin_api::PluginPropertyDescriptor {
                key: "owner",
                label: "Owner",
                kind: spiti_plugin_api::PluginPropertyKind::Text,
                live_only: false,
            }]
        }

        fn extract_note_properties(
            &self,
            entries: &[spiti_plugin_api::PluginNoteEntry],
        ) -> Vec<(String, String)> {
            entries
                .iter()
                .filter_map(|entry| {
                    if entry.key == "owner" {
                        serde_json::from_str::<String>(&entry.value_json)
                            .ok()
                            .map(|val| ("owner".to_string(), val))
                    } else {
                        None
                    }
                })
                .collect()
        }

        fn invoke_note_action(
            &self,
            _ctx: &PluginNoteActionContext,
            store: &dyn PluginNoteStore,
            action_id: &str,
            payload: &serde_json::Value,
        ) -> Result<serde_json::Value, PluginError> {
            let encoded = payload.to_string();
            match action_id {
                "set" => {
                    store.upsert_entry("prop-test", "owner", &encoded)?;
                    Ok(serde_json::json!({"ok": true}))
                }
                "invalid-after-write" => {
                    store.upsert_entry("prop-test", "owner", &encoded)?;
                    Err(PluginError::InvalidAction(
                        "post-write validation failed".to_string(),
                    ))
                }
                "panic-after-write" => {
                    store.upsert_entry("prop-test", "owner", &encoded)?;
                    panic!("panic after partial write")
                }
                other => Err(PluginError::NotFound(other.to_string())),
            }
        }
    }

    #[test]
    fn drain_plugin_data_changes_skips_own_origin_recovers_partial_failures_and_survives_300_prose_saves()
     {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("workspace.sqlite");
        let ui_peer = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        ui_peer
            .create_group("Drain test".into(), "Alex".into(), true)
            .unwrap();
        ui_peer
            .save_note("note.md".into(), "# Note\nInitial".into())
            .unwrap();

        let (_shared_store, cli_peer) =
            LocalNotes::attach_live_peer(&state_path, None).expect("attach co-hosted peer");
        let cli_peer =
            cli_peer.with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));

        // 1. UI peer writes plugin data -> skipped on UI peer's drain, visible on co-hosted CLI peer.
        let res = ui_peer
            .invoke_plugin_note_action(
                "/note".into(),
                "prop-test".into(),
                "set".into(),
                r#""alice""#.into(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        assert!(res.did_mutate);
        let ui_self_delta = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(!ui_self_delta.full_refresh);
        assert!(ui_self_delta.changed_notes.is_empty());
        assert!(ui_self_delta.updated_properties.is_empty());

        let cli_delta = cli_peer.drain_plugin_data_changes().unwrap();
        assert!(!cli_delta.full_refresh);
        assert_eq!(
            cli_delta.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/note".into(),
                storage_path: "note.md".into(),
            }]
        );
        assert_eq!(cli_delta.updated_properties.len(), 1);
        assert_eq!(cli_delta.updated_properties[0].value, "alice");

        // 2. Typed PluginError after mutation preserves the exact error variant (NOT ProviderFailure)
        // AND records an un-suppressed entry so the same peer recovers it on drain.
        let rev_before_err = ui_peer.sync_snapshot();
        let typed_err = ui_peer
            .invoke_plugin_note_action(
                "/note".into(),
                "prop-test".into(),
                "invalid-after-write".into(),
                r#""bob""#.into(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap_err();
        assert!(
            matches!(
                typed_err,
                FfiPluginError::InvalidAction { ref detail } if detail.contains("post-write validation failed")
            ),
            "typed error must stay InvalidAction, got: {typed_err:?}"
        );
        let rev_after_err = ui_peer.sync_snapshot();
        assert!(rev_after_err.plugin_data_revision > rev_before_err.plugin_data_revision);
        assert_eq!(rev_after_err.data_revision, rev_before_err.data_revision);
        let recovery_delta = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(!recovery_delta.full_refresh);
        assert_eq!(recovery_delta.changed_notes.len(), 1);
        assert_eq!(recovery_delta.updated_properties[0].value, "bob");
        let _ = cli_peer.drain_plugin_data_changes().unwrap();

        // 3. Panic after mutation also records an un-suppressed recovery entry.
        let panic_err = ui_peer
            .invoke_plugin_note_action(
                "/note".into(),
                "prop-test".into(),
                "panic-after-write".into(),
                r#""carol""#.into(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap_err();
        assert!(matches!(panic_err, FfiPluginError::ProviderFailure { .. }));
        let panic_recovery = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(!panic_recovery.full_refresh);
        assert_eq!(panic_recovery.changed_notes.len(), 1);
        assert_eq!(panic_recovery.updated_properties[0].value, "carol");
        let _ = cli_peer.drain_plugin_data_changes().unwrap();

        // 4. 300 prose autosaves overflow RoomChangeLog (> 256) without overflowing plugin_changes.
        let cli_write = cli_peer
            .invoke_plugin_note_action(
                "/note".into(),
                "prop-test".into(),
                "set".into(),
                r#""dave""#.into(),
                "agent".into(),
                "agent".into(),
                None,
            )
            .unwrap();
        assert!(cli_write.did_mutate);
        for i in 0..300 {
            ui_peer
                .save_note("note.md".into(), format!("# Note\nAutosave {i}"))
                .unwrap();
        }
        let after_autosaves = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(
            !after_autosaves.full_refresh,
            "300 prose autosaves must not overflow dedicated plugin_changes ring"
        );
        assert_eq!(
            after_autosaves.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/note".into(),
                storage_path: "note.md".into(),
            }]
        );
        assert_eq!(after_autosaves.updated_properties[0].value, "dave");
    }

    #[test]
    fn drain_plugin_data_changes_enforces_path_scope_on_incremental_and_full_refresh_and_drafts() {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("scoped.sqlite");
        let notes = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        notes
            .create_group("Scoped drain".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("allowed/in-scope.md".into(), "# Allowed".into())
            .unwrap();
        notes
            .save_note("secret/hidden.md".into(), "# Secret".into())
            .unwrap();

        // Create an active draft in allowed/ as well as a losing published claim at allowed/in-scope.md.
        let draft_id = uuid::Uuid::new_v4();
        let loser_id = uuid::Uuid::max();
        let (allowed_id, secret_id) = {
            let mut store = notes.store_lock().unwrap();
            let catalog_cp = store.load(crate::workspace::CATALOG_ROOM).unwrap();
            let catalog = crate::workspace::Catalog::load(&catalog_cp.document).unwrap();
            let allowed_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "allowed/in-scope.md")
                .unwrap()
                .document;
            let secret_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "secret/hidden.md")
                .unwrap()
                .document;
            // Insert losing claim (larger UUID than allowed_id) at the same path.
            catalog
                .insert(
                    &catalog_cp.document,
                    loser_id,
                    &WorkspacePath::parse("allowed/in-scope.md").unwrap(),
                )
                .unwrap();
            // Insert active draft in allowed/.
            catalog
                .insert_draft(
                    &catalog_cp.document,
                    draft_id,
                    &WorkspacePath::parse("allowed/draft.md").unwrap(),
                    None,
                )
                .unwrap();
            let draft_room = crate::workspace::note_room(draft_id);
            let draft_cp = store.load(&draft_room).unwrap();
            crate::workspace::write_note_content(&draft_cp.document, "# Draft").unwrap();
            store
                .save_all(&[
                    (crate::workspace::CATALOG_ROOM, &catalog_cp),
                    (draft_room.as_str(), &draft_cp),
                ])
                .unwrap();
            (allowed_id, secret_id)
        };

        // Restrict this peer to /allowed.
        notes.set_path_scope(vec!["/allowed".into()]).unwrap();
        let _ = notes.drain_plugin_data_changes().unwrap();

        // Helper to write a foreign (local_origin: None) plugin room directly into store.
        let write_foreign_plugin = |note_id: uuid::Uuid, val: &str| {
            let mut store = notes.store_lock().unwrap();
            let room = crate::plugins::note_data::plugin_data_room(note_id);
            let cp = store.load(&room).unwrap();
            cp.document
                .get_map("plugin:prop-test")
                .insert("owner", val)
                .unwrap();
            cp.document.commit();
            store.save(&room, &cp).unwrap();
        };

        // 1. Incremental drain: write to allowed published note, allowed draft, loser claim, and secret note.
        write_foreign_plugin(allowed_id, r#""in-scope-owner""#);
        write_foreign_plugin(draft_id, r#""draft-owner""#);
        write_foreign_plugin(loser_id, r#""loser-owner""#);
        write_foreign_plugin(secret_id, r#""secret-owner""#);

        let inc = notes.drain_plugin_data_changes().unwrap();
        assert!(!inc.full_refresh);
        let paths: Vec<&str> = inc
            .changed_notes
            .iter()
            .map(|n| n.storage_path.as_str())
            .collect();
        assert_eq!(paths, vec!["allowed/in-scope.md", "allowed/draft.md"]);
        assert!(
            inc.changed_notes
                .iter()
                .all(|n| !n.storage_path.starts_with("secret/")),
            "incremental drain must filter out-of-scope notes"
        );
        let prop_values: BTreeSet<(&str, &str)> = inc
            .updated_properties
            .iter()
            .map(|p| (p.storage_path.as_str(), p.value.as_str()))
            .collect();
        assert_eq!(
            prop_values,
            BTreeSet::from([
                ("allowed/in-scope.md", "in-scope-owner"),
                ("allowed/draft.md", "draft-owner"),
            ])
        );

        // 2. Full refresh (overflow > 256 foreign plugin writes): must STILL enforce PathScope.
        for i in 0..270 {
            let target = if i % 2 == 0 { allowed_id } else { secret_id };
            write_foreign_plugin(target, &format!(r#""rev-{i}""#));
        }
        let full = notes.drain_plugin_data_changes().unwrap();
        assert!(full.full_refresh);
        assert!(full.changed_notes.is_empty());
        assert!(
            full.updated_properties
                .iter()
                .all(|p| !p.storage_path.starts_with("secret/")),
            "full_refresh drain must enforce PathScope, leaked: {:?}",
            full.updated_properties
        );
        assert!(
            full.updated_properties
                .iter()
                .any(|p| p.storage_path == "allowed/in-scope.md"),
            "full_refresh must include in-scope published note"
        );
        assert!(
            full.updated_properties
                .iter()
                .any(|p| p.storage_path == "allowed/draft.md"),
            "full_refresh must include in-scope active draft"
        );
    }

    #[test]
    fn drain_plugin_data_changes_records_deleted_plugin_rooms_and_moves() {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("deleted-rooms.sqlite");
        let notes = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        notes
            .create_group("Deleted rooms".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("Notes/Old.md".into(), "# Old".into())
            .unwrap();
        notes
            .save_note("Notes/New.md".into(), "# New".into())
            .unwrap();

        let (old_id, new_id) = {
            let store = notes.store_lock().unwrap();
            let catalog_cp = store.load(crate::workspace::CATALOG_ROOM).unwrap();
            let catalog = crate::workspace::Catalog::load(&catalog_cp.document).unwrap();
            let old_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "Notes/Old.md")
                .unwrap()
                .document;
            let new_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "Notes/New.md")
                .unwrap()
                .document;
            (old_id, new_id)
        };

        // 1. Seed a plugin sidecar on Notes/Old.md and drain it.
        let res = notes
            .invoke_plugin_note_action(
                "/Notes/Old".into(),
                "prop-test".into(),
                "set".into(),
                r#""alice""#.into(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        assert!(res.did_mutate);
        let _ = notes.drain_plugin_data_changes().unwrap();

        // 2. Delete ONLY the plugin room via save_and_delete_rooms(&[], &[plugin_room]).
        let old_plugin_room = crate::plugins::note_data::plugin_data_room(old_id);
        {
            let mut store = notes.store_lock().unwrap();
            store
                .save_and_delete_rooms(&[], &[old_plugin_room.as_str()])
                .unwrap();
        }
        let after_delete = notes.drain_plugin_data_changes().unwrap();
        assert!(!after_delete.full_refresh);
        assert_eq!(
            after_delete.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/Notes/Old".into(),
                storage_path: "Notes/Old.md".into(),
            }]
        );
        assert!(
            after_delete.updated_properties.is_empty(),
            "deleting plugin room must clear its indexed properties"
        );

        // 3. Re-seed Notes/Old.md and move its plugin room to Notes/New.md via copy_plugin_data_on_move.
        notes
            .invoke_plugin_note_action(
                "/Notes/Old".into(),
                "prop-test".into(),
                "set".into(),
                r#""moved-owner""#.into(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        let _ = notes.drain_plugin_data_changes().unwrap();

        {
            let mut store = notes.store_lock().unwrap();
            let copied =
                crate::plugins::note_data::copy_plugin_data_on_move(&mut store, old_id, new_id)
                    .unwrap();
            assert!(copied);
        }
        let after_move = notes.drain_plugin_data_changes().unwrap();
        assert!(!after_move.full_refresh);
        let moved_paths: BTreeSet<&str> = after_move
            .changed_notes
            .iter()
            .map(|n| n.logical_path.as_str())
            .collect();
        assert_eq!(moved_paths, BTreeSet::from(["/Notes/Old", "/Notes/New"]));
        assert_eq!(after_move.updated_properties.len(), 1);
        assert_eq!(
            after_move.updated_properties[0].storage_path,
            "Notes/New.md"
        );
        assert_eq!(after_move.updated_properties[0].value, "moved-owner");
    }
}
