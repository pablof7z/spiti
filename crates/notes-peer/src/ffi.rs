use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, ensure};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    folder::FolderProjection,
    group::{self, GroupInvite, PEOPLE_ROOM, People, PeopleFile},
    group_mobile::{
        GroupMobile, PeerSyncSnapshot, read_initial_sync_complete, read_note_download_locked,
    },
    history::{self, RESTORE_COMMIT_MESSAGE, USER_SAVE_COMMIT_MESSAGE},
    logical_path::{
        LogicalPath, PathResolver, WorkspaceLinkTarget,
        format_markdown_destination as core_format_markdown_destination,
        is_explicit_relative_path as core_is_explicit_relative_path,
        parse_standalone_attachment_line as core_parse_standalone_attachment_line,
    },
    markdown::MarkdownRoot,
    presence::{PeerPresence, PresenceActivity, Presentity},
    workspace::{
        ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog, CatalogEntry, SETTINGS_ROOM,
        SettingsCatalog, SettingsEntry,
    },
    workspace_ops,
    workspace_path::{AssetPath, AttachmentKind, SettingsPath, WorkspacePath},
};

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNotePresence {
    pub path: String,
    pub active: Vec<PeerPresence>,
    pub properties: HashMap<String, crate::property_schema::PropertyObservation>,
    pub last_seen_ms: u64,
    pub last_endpoint: String,
    pub last_presentity: Presentity,
    pub last_name: String,
}

impl PeerNotePresence {
    fn from_summary(path: String, summary: &crate::presence::NotePresenceSummary) -> Self {
        Self {
            path,
            properties: summary.properties(),
            active: summary.active.clone(),
            last_seen_ms: summary.last_seen_ms,
            last_endpoint: summary.last_endpoint.clone(),
            last_presentity: summary.last_presentity.clone(),
            last_name: summary.last_name.clone(),
        }
    }
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WorkspaceError {
    #[error("Could not open notes storage")]
    Open,
    #[error("Could not load notes")]
    Read,
    #[error("Could not save the note")]
    Save,
    #[error("The invite does not match this workspace")]
    InvalidInvite,
    #[error("Workspace approval is required")]
    ApprovalRequired,
    #[error("The workspace peer is unavailable")]
    Unavailable,
}

enum NoteWriteCondition<'a> {
    Missing,
    Unchanged(&'a str),
    EditorBase(&'a PeerNoteEditSnapshot),
    ExclusiveLink {
        source: &'a WorkspacePath,
        replacement: &'a str,
    },
}

enum NoteWriteOutcome {
    Rejected,
    Saved,
}

#[derive(uniffi::Record)]
pub struct PeerPublishedDraft {
    pub note: PeerNote,
    pub visibility: PeerFileVisibility,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[derive(uniffi::Record)]
pub struct PeerNote {
    pub path: String,
    pub markdown: String,
    pub is_draft: bool,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by_id: Option<String>,
    pub created_by_name: Option<String>,
    pub updated_by_id: Option<String>,
    pub updated_by_name: Option<String>,
    pub note_id: String,
    pub remote_version: String,
    pub content_hash: String,
    pub edit_base: Arc<PeerNoteEditBase>,
    pub resolved_properties: HashMap<String, crate::property_schema::PropertyObservation>,
}

#[derive(uniffi::Record)]
pub struct PeerWorkspaceSnapshot {
    pub notes: Vec<PeerNote>,
    pub visibility: PeerFileVisibility,
    pub roster: Option<PeerRoster>,
    pub property_types: HashMap<String, String>,
    pub unavailable_property_keys: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct PeerNoteRefresh {
    pub notes: Vec<PeerNote>,
    pub visibility: Option<PeerFileVisibility>,
}

#[derive(uniffi::Record)]
pub struct PeerFileVisibility {
    pub active_paths: Vec<String>,
    pub archive_ancestors: HashMap<String, String>,
}

impl From<&crate::checkpoint::FileCatalog> for PeerFileVisibility {
    fn from(files: &crate::checkpoint::FileCatalog) -> Self {
        Self {
            active_paths: files
                .active_paths()
                .map(|path| path.as_str().to_owned())
                .collect(),
            archive_ancestors: files.archive_ancestors(),
        }
    }
}

/// The snapshot an editor used to produce an edit. The note ID prevents a
/// draft for a deleted note from being applied to its replacement.
#[derive(Debug, PartialEq, Eq, uniffi::Object)]
pub struct PeerNoteEditBase {
    note_id: Uuid,
    version: loro::VersionVector,
}

#[derive(Clone, uniffi::Record)]
pub struct PeerNoteEditSnapshot {
    pub base: Arc<PeerNoteEditBase>,
    pub markdown: String,
}

pub struct PropertyReadContext {
    pub(crate) local_npub: Option<String>,
    pub(crate) presence: HashMap<String, crate::presence::NotePresenceSummary>,
    pub(crate) people: Option<People>,
    pub(crate) property_types: HashMap<String, String>,
    preloaded_plugin_props:
        Option<HashMap<String, Vec<crate::search_index::IndexedPluginProperty>>>,
}

impl PropertyReadContext {
    pub fn people(&self) -> Option<&People> {
        self.people.as_ref()
    }

    pub fn note_presence(&self, room: &str, path: &str) -> Option<PeerNotePresence> {
        self.presence
            .get(room)
            .map(|summary| PeerNotePresence::from_summary(path.to_owned(), summary))
    }
}

pub struct SearchNoteSnapshot {
    pub roster: Option<PeerRoster>,
    pub presence: Vec<PeerNotePresence>,
    pub property_types: HashMap<String, String>,
    pub unavailable_property_keys: Vec<String>,
    pub catalog_mappings: Vec<LogicalPathMapping>,
    pub view_definitions: Vec<crate::view_definition::ViewDefinition>,
    pub notes: Vec<SearchNote>,
}

#[derive(Clone, Debug)]
pub struct SearchNote {
    pub path: String,
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub properties: HashMap<String, crate::property_schema::PropertyObservation>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNoteWrite {
    pub path: String,
    pub markdown: String,
}

#[derive(uniffi::Record)]
pub struct PeerNoteEditResult {
    pub snapshot: PeerNoteEditSnapshot,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[derive(uniffi::Record)]
pub struct PeerConditionalSaveResult {
    pub saved: bool,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[uniffi::export]
pub fn read_checked_property(markdown: String) -> Option<bool> {
    crate::linked_checklist::read_checked_property(&markdown)
}

#[uniffi::export]
pub fn set_checked_property(markdown: String, checked: bool) -> String {
    crate::linked_checklist::set_checked_property(&markdown, checked)
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNoteDownload {
    pub received: u64,
    pub total: u64,
}

#[derive(uniffi::Record)]
pub struct PeerNoteChange {
    pub id: String,
    pub timestamp_ms: i64,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub agent_session_title: Option<String>,
    pub actor_system: Option<String>,
    pub actor_id: Option<String>,
    pub actor_handle: Option<String>,
    pub is_local_device: bool,
    pub is_folder_sync: bool,
    pub is_restore: bool,
    pub markdown: String,
    pub previous_markdown: Option<String>,
    pub added_lines: u32,
    pub removed_lines: u32,
    #[uniffi(default = [])]
    pub edit_targets: Vec<crate::presence::EditTarget>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum PeerAttachmentKind {
    Image,
    Audio,
    File,
}

impl From<AttachmentKind> for PeerAttachmentKind {
    fn from(kind: AttachmentKind) -> Self {
        match kind {
            AttachmentKind::Image => Self::Image,
            AttachmentKind::Audio => Self::Audio,
            AttachmentKind::File => Self::File,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct PeerAssetMeta {
    pub path: String,
    pub blake3_hash: String,
    pub byte_len: u64,
    pub kind: PeerAttachmentKind,
    pub local_path: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum ResolvedWorkspaceLink {
    External {
        url: String,
    },
    Attachment {
        asset_path: String,
        kind: PeerAttachmentKind,
    },
    Note {
        storage_path: String,
    },
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct ParsedAttachmentLine {
    pub label: String,
    pub target: String,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct PeerWorkspaceMoveResult {
    pub primary_new_path: String,
    pub note_mapping: HashMap<String, String>,
    pub asset_mapping: HashMap<String, String>,
}

#[derive(uniffi::Record)]
pub struct PeerPerson {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
    pub avatar: Option<Vec<u8>>,
    pub endpoints: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct PeerRoster {
    pub current_member_id: Option<String>,
    pub members: Vec<PeerPerson>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerDevice {
    pub endpoint: String,
    pub device_id: Option<String>,
    pub device_name: Option<String>,
    pub device_class: Option<String>,
    pub is_current_endpoint: bool,
}

#[derive(uniffi::Record)]
pub struct PeerInviteInfo {
    pub group_id: String,
    pub group_name: String,
}

static NEXT_LOCAL_NOTES_ORIGIN_ID: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(1);

#[derive(uniffi::Object)]
pub struct LocalNotes {
    pub(crate) store: Arc<Mutex<CheckpointStore>>,
    commit_rx: tokio::sync::watch::Receiver<crate::checkpoint::StoreMeta>,
    reconcile_lock: Mutex<()>,
    pub(crate) peer: Arc<GroupMobile>,
    pub(crate) folder: Option<Arc<MarkdownRoot>>,
    plugins: Arc<crate::plugins::PluginRegistry>,
    local_settings: Arc<crate::local_settings::LocalSettingsIndex>,
    origin_id: u64,
    last_drained_plugin_seq: Mutex<u64>,
    pub(crate) note_observation: crate::plugins::note_observation::NoteObservation,
}

type LivePeerEntry = (
    std::sync::Weak<Mutex<CheckpointStore>>,
    std::sync::Weak<GroupMobile>,
    std::sync::Weak<crate::plugins::PluginRegistry>,
    std::sync::Weak<crate::local_settings::LocalSettingsIndex>,
);

static LIVE_PEERS: std::sync::LazyLock<Mutex<HashMap<PathBuf, LivePeerEntry>>> =
    std::sync::LazyLock::new(|| Mutex::new(HashMap::new()));

fn canonical_state_key(path: &Path) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn register_live_peer(
    state_path: &Path,
    store: &Arc<Mutex<CheckpointStore>>,
    peer: &Arc<GroupMobile>,
    plugins: &Arc<crate::plugins::PluginRegistry>,
    local_settings: &Arc<crate::local_settings::LocalSettingsIndex>,
) {
    if let Ok(mut map) = LIVE_PEERS.lock() {
        map.retain(|_, (s, p, _, _)| s.strong_count() > 0 && p.strong_count() > 0);
        map.insert(
            canonical_state_key(state_path),
            (
                Arc::downgrade(store),
                Arc::downgrade(peer),
                Arc::downgrade(plugins),
                Arc::downgrade(local_settings),
            ),
        );
    }
}

impl LocalNotes {
    fn build_local_notes(
        store: Arc<Mutex<CheckpointStore>>,
        peer: Arc<GroupMobile>,
        folder: Option<Arc<MarkdownRoot>>,
        plugins: Arc<crate::plugins::PluginRegistry>,
        local_settings: Arc<crate::local_settings::LocalSettingsIndex>,
    ) -> Self {
        let (initial_plugin_seq, commit_rx, note_observation) = {
            let guard = store.lock().expect("checkpoint store lock poisoned");
            (
                guard.commit_seq(),
                guard.subscribe_commits(),
                crate::plugins::note_observation::NoteObservation::new(&guard),
            )
        };
        Self {
            store,
            commit_rx,
            note_observation,
            reconcile_lock: Mutex::new(()),
            peer,
            folder,
            plugins,
            local_settings,
            origin_id: NEXT_LOCAL_NOTES_ORIGIN_ID
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            last_drained_plugin_seq: Mutex::new(initial_plugin_seq),
        }
    }

    /// Attaches to an already-open in-process `LocalNotes` for `state_path`, sharing
    /// the exact `CheckpointStore`, `SyncHub`, `Presence`, `PluginRegistry`, `LocalSettingsIndex`,
    /// and `LocalBlobStore`.
    pub fn attach_live_peer(
        state_path: &Path,
        folder: Option<Arc<MarkdownRoot>>,
    ) -> Option<(Arc<Mutex<CheckpointStore>>, Self)> {
        let key = canonical_state_key(state_path);
        let (store, peer, plugins, local_settings) = {
            let map = LIVE_PEERS.lock().ok()?;
            let (weak_store, weak_peer, weak_plugins, weak_settings) = map.get(&key)?;
            (
                weak_store.upgrade()?,
                weak_peer.upgrade()?,
                weak_plugins
                    .upgrade()
                    .unwrap_or_else(|| Arc::new(crate::plugins::PluginRegistry::from_compiled())),
                weak_settings
                    .upgrade()
                    .unwrap_or_else(|| Arc::new(crate::local_settings::LocalSettingsIndex::new())),
            )
        };
        let local = Self::build_local_notes(store.clone(), peer, folder, plugins, local_settings);
        Some((store, local))
    }

    pub(crate) fn origin_id(&self) -> u64 {
        self.origin_id
    }

    pub(crate) fn last_drained_plugin_seq(&self) -> &Mutex<u64> {
        &self.last_drained_plugin_seq
    }
    pub(crate) fn store_lock(
        &self,
    ) -> std::result::Result<std::sync::MutexGuard<'_, CheckpointStore>, String> {
        self.store
            .lock()
            .map_err(|_| "could not lock notes store".to_string())
    }

    pub(crate) fn store_mutex(&self) -> &Mutex<CheckpointStore> {
        self.store.as_ref()
    }

    pub(crate) fn store_arc(&self) -> Arc<Mutex<CheckpointStore>> {
        Arc::clone(&self.store)
    }

    pub(crate) fn peer_arc(&self) -> Arc<GroupMobile> {
        Arc::clone(&self.peer)
    }

    pub(crate) fn plugin_registry(&self) -> &crate::plugins::PluginRegistry {
        self.plugins.as_ref()
    }

    pub(crate) fn local_settings_index(&self) -> &crate::local_settings::LocalSettingsIndex {
        self.local_settings.as_ref()
    }

    #[cfg(test)]
    pub(crate) fn with_plugin_registry(mut self, plugins: crate::plugins::PluginRegistry) -> Self {
        let registry = Arc::new(plugins.clone());
        if let Ok(mut store) = self.store.lock() {
            store
                .set_plugin_registry(registry)
                .expect("rebuild search index for test plugin registry");
        }
        self.plugins = Arc::new(plugins);
        self
    }

    pub(crate) fn path_settings_locked(
        store: &CheckpointStore,
    ) -> Result<
        std::collections::BTreeMap<String, serde_json::Map<String, serde_json::Value>>,
        WorkspaceError,
    > {
        if !store
            .contains(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?
        {
            return Ok(std::collections::BTreeMap::new());
        }
        let catalog_doc = store
            .load(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?;
        let catalog =
            SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Read)?;
        let mut out = std::collections::BTreeMap::new();
        for group in catalog.claims().into_values() {
            let Some(winner) = group.iter().min_by_key(|entry| entry.document) else {
                continue;
            };
            let merged = Self::read_settings_claims(store, &group, false)?;
            if merged.is_empty() {
                continue;
            }
            out.insert(winner.path.scope_path(), merged);
        }
        Ok(out)
    }

    pub(crate) fn group_id_locked(store: &CheckpointStore) -> String {
        GroupMobile::people(store)
            .ok()
            .flatten()
            .map(|p| p.group.id.to_string())
            .unwrap_or_default()
    }

    pub(crate) fn mutate_root_settings_map<E, F>(
        &self,
        map_store_err: impl Fn(WorkspaceError) -> E,
        mutate: F,
    ) -> Result<(), E>
    where
        F: FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> Result<(), E>,
    {
        self.mutate_settings_map(map_store_err, |_| Ok("/".to_string()), mutate)
    }

    pub(crate) fn mutate_settings_map<E, F>(
        &self,
        map_store_err: impl Fn(WorkspaceError) -> E,
        resolve_scope: impl FnOnce(&mut CheckpointStore) -> Result<String, E>,
        mutate: F,
    ) -> Result<(), E>
    where
        F: FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> Result<(), E>,
    {
        let mut store = self
            .store
            .lock()
            .map_err(|_| map_store_err(WorkspaceError::Save))?;
        let scope = resolve_scope(&mut store)?;
        let settings_path = SettingsPath::from_scope_path(&scope)
            .map_err(|_| map_store_err(WorkspaceError::Save))?;
        let mut mutation_err: Option<E> = None;
        let result =
            self.update_path_settings_locked(&mut store, settings_path, |store, entries, _| {
                let mut existing_map = Self::read_settings_claims(store, entries, true)?;
                match mutate(&mut existing_map) {
                    Ok(()) => Ok(if existing_map.is_empty() {
                        None
                    } else {
                        Some(existing_map)
                    }),
                    Err(err) => {
                        mutation_err = Some(err);
                        Err(WorkspaceError::Save)
                    }
                }
            });
        if let Some(err) = mutation_err {
            return Err(err);
        }
        result.map_err(map_store_err)?;
        drop(store);
        if scope == "/" {
            self.local_settings.invalidate();
        }
        self.peer.nudge_sync();
        Ok(())
    }
}

#[uniffi::export]
pub fn inspect_invite(token: String) -> Option<PeerInviteInfo> {
    GroupInvite::decode(&token)
        .ok()
        .map(|invite| PeerInviteInfo {
            group_id: invite.group.id.to_string(),
            group_name: invite.group.name,
        })
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct LogicalPathMapping {
    pub storage_path: String,
    pub logical_path: String,
    pub companion_dir: String,
    #[serde(default)]
    pub logical_matches_storage_path: bool,
}

impl LogicalPathMapping {
    pub fn from_path(resolver: &PathResolver, storage: &WorkspacePath) -> Self {
        let info = resolver.info_for_storage(storage);
        Self {
            storage_path: info.storage_path.as_str().to_owned(),
            logical_path: info.logical_path.as_str().to_owned(),
            companion_dir: info.companion_dir,
            logical_matches_storage_path: info.logical_matches_storage_path,
        }
    }

    pub fn into_path_info(self) -> Result<crate::logical_path::LogicalPathInfo> {
        Ok(crate::logical_path::LogicalPathInfo {
            storage_path: WorkspacePath::parse_normalized(&self.storage_path)?,
            logical_path: LogicalPath::parse(&self.logical_path)?,
            companion_dir: self.companion_dir,
            logical_matches_storage_path: self.logical_matches_storage_path,
        })
    }
}

#[uniffi::export]
pub fn normalize_note_path(path: String) -> Option<String> {
    let path: String = path.trim_start_matches('/').nfc().collect();
    WorkspacePath::parse(&path)
        .ok()
        .map(|valid| valid.as_str().to_owned())
}

#[uniffi::export]
pub fn normalize_asset_path(path: String) -> Option<String> {
    let path: String = path.trim_start_matches('/').nfc().collect();
    AssetPath::parse(&path)
        .ok()
        .map(|valid| valid.as_str().to_owned())
}

#[uniffi::export]
pub fn classify_attachment_kind(path: String) -> PeerAttachmentKind {
    AttachmentKind::from_path(&path).into()
}

#[uniffi::export]
pub fn format_markdown_destination(relative_path: String) -> String {
    core_format_markdown_destination(&relative_path)
}

#[uniffi::export]
pub fn is_external_url(target: String) -> bool {
    crate::logical_path::is_external_url(&target)
}

#[uniffi::export]
pub fn parse_standalone_attachment_line(line: String) -> Option<ParsedAttachmentLine> {
    core_parse_standalone_attachment_line(&line)
        .map(|(label, target)| ParsedAttachmentLine { label, target })
}

#[uniffi::export]
pub fn propose_asset_path(
    companion_dir: String,
    original_filename: String,
    existing: Vec<PeerAssetMeta>,
    new_blake3_hash: String,
) -> Option<String> {
    let pairs: Vec<(String, String)> = existing
        .into_iter()
        .map(|e| (e.path, e.blake3_hash))
        .collect();
    AssetPath::propose_in_dir(&companion_dir, &original_filename, &pairs, &new_blake3_hash)
        .ok()
        .map(|p| p.as_str().to_owned())
}

#[uniffi::export]
pub fn hash_file_blake3(file_path: String) -> Result<String, WorkspaceError> {
    let (hash, _) =
        crate::blobs::hash_file_blake3(Path::new(&file_path)).map_err(|_| WorkspaceError::Read)?;
    Ok(blake3::Hash::from_bytes(hash).to_hex().to_string())
}

#[uniffi::export]
pub fn logical_parent_path(logical_path: String) -> Option<String> {
    let logical = LogicalPath::parse(&logical_path).ok()?;
    Some(
        logical
            .parent()
            .unwrap_or_else(LogicalPath::root)
            .as_str()
            .to_owned(),
    )
}

#[uniffi::export]
pub fn is_explicit_relative_path(reference: String) -> bool {
    core_is_explicit_relative_path(&reference)
}

#[uniffi::export]
pub fn bind_relative_logical_path(reference: String, base: String) -> Option<String> {
    let base = LogicalPath::parse(&base).ok()?;
    Some(base.resolve_relative(&reference)?.as_str().to_owned())
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWritePathResolution {
    Existing {
        storage_path: String,
    },
    Create {
        storage_path: String,
    },
    InvalidPath {
        detail: String,
    },
    StorageCollision {
        occupied_storage_path: String,
        owner_logical_path: String,
        detail: String,
    },
}

#[derive(uniffi::Record)]
pub struct WorkspaceScopeLocation {
    pub directory: String,
    pub leaf: String,
    pub owner_storage_path: Option<String>,
}

#[uniffi::export]
pub fn resolve_workspace_scope(
    logical_path: String,
    existing_storage_paths: Vec<String>,
) -> Option<WorkspaceScopeLocation> {
    LogicalPathResolver::new(existing_storage_paths, Vec::new()).resolve_scope(logical_path)
}

#[derive(uniffi::Object)]
pub struct LogicalPathResolver {
    inner: PathResolver,
    live_assets: HashMap<String, AssetPath>,
    mappings: Vec<LogicalPathMapping>,
}

#[uniffi::export]
impl LogicalPathResolver {
    #[uniffi::constructor]
    pub fn new(existing_storage_paths: Vec<String>, existing_asset_paths: Vec<String>) -> Self {
        let parsed: Vec<WorkspacePath> = existing_storage_paths
            .iter()
            .filter_map(|p| WorkspacePath::parse_normalized(p).ok())
            .collect();
        let inner = PathResolver::new(&parsed);
        let live_assets = existing_asset_paths
            .iter()
            .filter_map(|p| {
                let normalized: String = p.trim_start_matches('/').nfc().collect();
                AssetPath::parse(&normalized)
                    .ok()
                    .map(|ap| (ap.comparison_key(), ap))
            })
            .collect();
        let mappings = parsed
            .iter()
            .map(|storage| LogicalPathMapping::from_path(&inner, storage))
            .collect();
        Self {
            inner,
            live_assets,
            mappings,
        }
    }

    #[uniffi::constructor]
    pub fn from_mappings(mappings: Vec<LogicalPathMapping>) -> Result<Self, WorkspaceError> {
        let infos = mappings
            .iter()
            .cloned()
            .map(LogicalPathMapping::into_path_info)
            .collect::<Result<Vec<_>>>()
            .map_err(|_| WorkspaceError::Read)?;
        Ok(Self {
            inner: PathResolver::from_resolved_paths(infos),
            live_assets: HashMap::new(),
            mappings,
        })
    }

    pub fn mappings(&self) -> Vec<LogicalPathMapping> {
        self.mappings.clone()
    }

    pub fn logical_path_for_storage(&self, storage_path: String) -> Option<String> {
        let target = WorkspacePath::parse_normalized(&storage_path).ok()?;
        Some(self.inner.logical_for_storage(&target).as_str().to_owned())
    }

    pub fn resolve_logical_note_path(&self, logical_path: String) -> Option<String> {
        let logical = LogicalPath::parse(&logical_path).ok()?;
        self.inner
            .resolve_existing(&logical)
            .map(|p| p.as_str().to_owned())
    }

    pub fn resolve_for_write(&self, logical_path: String) -> FfiWritePathResolution {
        let logical = match LogicalPath::parse(&logical_path) {
            Ok(logical) => logical,
            Err(err) => {
                return FfiWritePathResolution::InvalidPath {
                    detail: err.to_string(),
                };
            }
        };
        match self.inner.resolve_for_write(&logical) {
            Ok(crate::logical_path::ResolvedWrite::Existing(path)) => {
                FfiWritePathResolution::Existing {
                    storage_path: path.as_str().to_owned(),
                }
            }
            Ok(crate::logical_path::ResolvedWrite::Create(path)) => {
                FfiWritePathResolution::Create {
                    storage_path: path.as_str().to_owned(),
                }
            }
            Err(crate::logical_path::ResolveWriteError::InvalidPath { detail }) => {
                FfiWritePathResolution::InvalidPath { detail }
            }
            Err(crate::logical_path::ResolveWriteError::StorageCollision {
                occupied_storage_path,
                owner_logical_path,
                detail,
            }) => FfiWritePathResolution::StorageCollision {
                occupied_storage_path,
                owner_logical_path,
                detail,
            },
        }
    }

    pub fn resolve_catalog_identity(&self, authored_path: String) -> Option<String> {
        let identity = LogicalPath::parse_identity(&authored_path).ok()?;
        self.inner
            .resolve_existing(&identity)
            .map(|path| path.as_str().to_owned())
    }

    pub fn has_existing_scope(&self, logical_path: String) -> bool {
        LogicalPath::parse_identity(&logical_path)
            .is_ok_and(|logical| self.inner.existing_scope(&logical).is_some())
    }

    pub fn resolve_scope(&self, logical_path: String) -> Option<WorkspaceScopeLocation> {
        let logical = LogicalPath::parse_identity(&logical_path).ok()?;
        let location = self.inner.resolve_scope(&logical);
        Some(WorkspaceScopeLocation {
            directory: location.directory,
            leaf: location.leaf,
            owner_storage_path: location.owner.map(|path| path.as_str().to_owned()),
        })
    }

    pub fn resolve_action_directory(&self, anchor: String, target: String) -> Option<String> {
        let anchor = LogicalPath::parse_identity(&anchor).ok()?;
        self.inner.resolve_action_directory(&anchor, &target)
    }

    pub fn existing_scope_folder(
        &self,
        logical_path: String,
        eligible_storage_paths: Option<Vec<String>>,
    ) -> Option<String> {
        let logical = LogicalPath::parse_identity(&logical_path).ok()?;
        let eligible: Option<HashSet<_>> = eligible_storage_paths.map(|paths| {
            paths
                .into_iter()
                .map(|path| crate::logical_path::path_comparison_key(&path))
                .collect()
        });
        self.inner.existing_scope_folder(&logical, |path| {
            eligible
                .as_ref()
                .is_none_or(|eligible| eligible.contains(&path.comparison_key()))
        })
    }

    pub fn resolve_workspace_link(
        &self,
        raw_target: String,
        from_storage_path: String,
    ) -> Option<ResolvedWorkspaceLink> {
        let from = WorkspacePath::parse_normalized(&from_storage_path).ok();
        self.inner
            .resolve_workspace_link(&raw_target, from.as_ref(), &self.live_assets)
            .map(convert_resolved_link)
    }

    pub fn resolve_embed_asset(
        &self,
        raw_target: String,
        from_storage_path: String,
    ) -> Option<String> {
        let from = WorkspacePath::parse_normalized(&from_storage_path).ok()?;
        self.inner
            .resolve_embed_asset(&raw_target, &from, &self.live_assets)
            .map(|p| p.as_str().to_owned())
    }
}

fn convert_resolved_link(target: WorkspaceLinkTarget) -> ResolvedWorkspaceLink {
    match target {
        WorkspaceLinkTarget::External(url) => ResolvedWorkspaceLink::External { url },
        WorkspaceLinkTarget::Attachment { path, kind } => ResolvedWorkspaceLink::Attachment {
            asset_path: path.as_str().to_owned(),
            kind: kind.into(),
        },
        WorkspaceLinkTarget::Note(path) => ResolvedWorkspaceLink::Note {
            storage_path: path.as_str().to_owned(),
        },
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, WorkspaceError> {
        let state_path = Path::new(&path);
        let store = CheckpointStore::open(state_path).map_err(|_| WorkspaceError::Open)?;
        let local =
            Self::from_store(Arc::new(Mutex::new(store))).map_err(|_| WorkspaceError::Open)?;
        register_live_peer(
            state_path,
            &local.store,
            &local.peer,
            &local.plugins,
            &local.local_settings,
        );
        Ok(local)
    }

    #[uniffi::constructor]
    pub fn open_with_folder(
        state_path: String,
        folder_path: String,
    ) -> Result<Self, WorkspaceError> {
        let state_ref = Path::new(&state_path);
        let mut store = CheckpointStore::open(state_ref).map_err(|_| WorkspaceError::Open)?;
        std::fs::create_dir_all(&folder_path).map_err(|_| WorkspaceError::Open)?;
        let folder = Arc::new(
            MarkdownRoot::open(Path::new(&folder_path)).map_err(|_| WorkspaceError::Open)?,
        );
        FolderProjection::new(&mut store, &folder)
            .ensure_folder_identity()
            .map_err(|_| WorkspaceError::Open)?;
        let local = Self::from_store_with_folder(Arc::new(Mutex::new(store)), Some(folder))
            .map_err(|_| WorkspaceError::Open)?;
        local.reconcile_folder().map_err(|_| WorkspaceError::Open)?;
        register_live_peer(
            state_ref,
            &local.store,
            &local.peer,
            &local.plugins,
            &local.local_settings,
        );
        Ok(local)
    }

    pub fn reconcile_folder(&self) -> Result<bool, WorkspaceError> {
        let Some(folder) = &self.folder else {
            return Ok(false);
        };
        let _reconcile_guard = self
            .reconcile_lock
            .lock()
            .map_err(|_| WorkspaceError::Save)?;
        FolderProjection::reconcile_notes_chunked(&self.store, folder)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn group_id(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.group.id.to_string()))
    }

    pub fn group_name(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.group.name))
    }

    pub fn rename_group(&self, name: String) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let people = GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Save)?
            .ok_or(WorkspaceError::ApprovalRequired)?;
        if !people.is_active_peer(&self.peer.endpoint_id()) {
            return Err(WorkspaceError::ApprovalRequired);
        }
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.rename_group(store, &name)
            })
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn auto_hide_properties(&self) -> Result<Vec<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.auto_hide_properties)
            .unwrap_or_else(group::default_auto_hide_properties))
    }

    pub fn set_auto_hide_properties(&self, keys: Vec<String>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let people = GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Save)?
            .ok_or(WorkspaceError::ApprovalRequired)?;
        if !people.is_active_peer(&self.peer.endpoint_id()) {
            return Err(WorkspaceError::ApprovalRequired);
        }
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.set_auto_hide_properties(store, &keys)
            })
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn path_settings(
        &self,
    ) -> Result<std::collections::HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let parsed = Self::path_settings_locked(&store)?;
        let mut out = std::collections::HashMap::with_capacity(parsed.len());
        for (scope_path, map) in parsed {
            let json = serde_json::to_string(&serde_json::Value::Object(map))
                .map_err(|_| WorkspaceError::Read)?;
            out.insert(scope_path, json);
        }
        Ok(out)
    }

    /// Reads the synced workspace property type registry from `PROPERTY_SCHEMA_ROOM`
    /// as `<normalized_key> -> <wire_type>` (e.g. `"due" -> "date"`).
    pub fn property_registry(
        &self,
    ) -> Result<std::collections::HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Self::property_registry_locked(&store).map_err(|_| WorkspaceError::Read)
    }

    /// Sets or removes a property's registered type in `PROPERTY_SCHEMA_ROOM`.
    /// Rejects system/read-only property keys and invalid wire type strings.
    pub fn set_property_type(
        &self,
        key: String,
        value_type: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let parsed_type = match value_type {
            None => None,
            Some(ref wire) => Some(
                crate::property_schema::FfiPropertyType::from_wire(wire)
                    .ok_or(WorkspaceError::Save)?,
            ),
        };
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        if let Some(people) = GroupMobile::people(&store).map_err(|_| WorkspaceError::Save)?
            && !people.is_active_peer(&self.peer.endpoint_id())
        {
            return Err(WorkspaceError::ApprovalRequired);
        }
        let checkpoint = store
            .load(crate::property_schema::PROPERTY_SCHEMA_ROOM)
            .map_err(|_| WorkspaceError::Save)?;
        crate::property_schema::set_property_type_in_doc(&checkpoint.document, &key, parsed_type)
            .map_err(|_| WorkspaceError::Save)?;
        store
            .save_with_local_origin(
                crate::property_schema::PROPERTY_SCHEMA_ROOM,
                &checkpoint,
                Some(self.origin_id),
            )
            .map_err(|_| WorkspaceError::Save)?;
        drop(store);
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn set_path_settings(
        &self,
        path: String,
        settings_json: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let requested_path =
            SettingsPath::from_scope_path(&path).map_err(|_| WorkspaceError::Save)?;
        let parsed_map = match settings_json {
            None => None,
            Some(raw) => {
                let value: serde_json::Value =
                    serde_json::from_str(&raw).map_err(|_| WorkspaceError::Save)?;
                let serde_json::Value::Object(map) = value else {
                    return Err(WorkspaceError::Save);
                };
                if map.is_empty() { None } else { Some(map) }
            }
        };

        self.update_path_settings(requested_path, |_, _, _| Ok(parsed_map))
    }

    pub fn set_path_settings_if_unchanged(
        &self,
        path: String,
        expected_json: Option<String>,
        settings_json: Option<String>,
    ) -> Result<bool, WorkspaceError> {
        let parse_map = |raw: Option<&str>| -> Result<serde_json::Map<String, serde_json::Value>, WorkspaceError> {
            match raw {
                None => Ok(serde_json::Map::new()),
                Some(s) => {
                    let value: serde_json::Value =
                        serde_json::from_str(s).map_err(|_| WorkspaceError::Save)?;
                    match value {
                        serde_json::Value::Object(map) => Ok(map),
                        _ => Err(WorkspaceError::Save),
                    }
                }
            }
        };
        let expected = parse_map(expected_json.as_deref())?;
        let next = parse_map(settings_json.as_deref())?;
        match self.mutate_settings_map(
            Some,
            |_| Ok(path),
            |current| {
                if *current != expected {
                    return Err(None);
                }
                *current = next;
                Ok(())
            },
        ) {
            Ok(()) => Ok(true),
            Err(None) => Ok(false),
            Err(Some(error)) => Err(error),
        }
    }

    /// Reads the current member's synced workspace layouts from root `.settings.json`.
    pub fn person_layouts(
        &self,
    ) -> Result<Vec<crate::layouts::WorkspaceLayoutRecord>, WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Read)?;
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let people = GroupMobile::people(&store).map_err(|_| WorkspaceError::Read)?;
        let person_key = self.current_person_key(people.as_ref())?;
        let root = if store
            .contains(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?
        {
            let catalog_doc = store
                .load(SETTINGS_ROOM)
                .map_err(|_| WorkspaceError::Read)?;
            let catalog =
                SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Read)?;
            let key = root_path.comparison_key();
            let entries = catalog.claims().get(&key).cloned().unwrap_or_default();
            Self::read_settings_claims(&store, &entries, false)?
        } else {
            serde_json::Map::new()
        };
        Ok(crate::layouts::read_person_layouts(&root, &person_key))
    }

    /// Creates or updates one workspace layout for the current member inside root `.settings.json`.
    pub fn upsert_person_layout(
        &self,
        layout: crate::layouts::WorkspaceLayoutRecord,
    ) -> Result<(), WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::upsert_person_layout(&mut root, &person_key, layout)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.peer.nudge_sync();
        Ok(())
    }

    /// Deletes one non-default workspace layout for the current member from root `.settings.json`.
    pub fn delete_person_layout(&self, layout_id: String) -> Result<(), WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::delete_person_layout(&mut root, &person_key, &layout_id)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.peer.nudge_sync();
        Ok(())
    }

    /// Updates one pinned path inside the specified workspace layout for the current member.
    pub fn set_layout_note_pinned(
        &self,
        layout_id: String,
        path: String,
        pinned: bool,
    ) -> Result<(), WorkspaceError> {
        let path = WorkspacePath::parse_normalized(&path).map_err(|_| WorkspaceError::Save)?;
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::set_layout_note_pinned(
                &mut root,
                &person_key,
                &layout_id,
                &path,
                pinned,
            )
            .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.peer.nudge_sync();
        Ok(())
    }

    /// Returns the group's configured start page logical path from root `.settings.json`
    /// (defaults to `"/home"` when unset or invalid).
    pub fn start_page(&self) -> Result<String, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        crate::start_page::read_start_page(&store)
            .map(|lp| lp.as_str().to_owned())
            .map_err(|_| WorkspaceError::Read)
    }

    /// Persists a non-root logical path (e.g. `"/home"`, `"/dashboard"`) as `start_page`
    /// in root `.settings.json`, notifies local observers, and nudges peer sync.
    pub fn set_start_page(&self, logical_path: String) -> Result<(), WorkspaceError> {
        let parsed = LogicalPath::parse(&logical_path).map_err(|_| WorkspaceError::Save)?;
        if parsed.is_root() {
            return Err(WorkspaceError::Save);
        }
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, _people| {
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::start_page::write_start_page_to_map(&mut root, &parsed)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.peer.nudge_sync();
        Ok(())
    }

    /// Resolves the storage path of the group's start page (falling back to `/home`
    /// or the first available top-level note if the configured page does not exist).
    pub fn resolved_start_page_path(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        crate::start_page::resolve_store_start_page_storage_path(&store)
            .map(|opt| opt.map(|wp| wp.as_str().to_owned()))
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn create_group(
        &self,
        name: String,
        display_name: String,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.create(store, &name, &display_name, local_fixture)
            })
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn endpoint_id(&self) -> String {
        self.peer.endpoint_id().to_string()
    }

    pub fn sign_agent_auth(&self, payload: Vec<u8>) -> Vec<u8> {
        self.peer.sign_agent_auth(&payload)
    }

    pub fn roster(&self) -> Result<Option<PeerRoster>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let roster = GroupMobile::people(&store).map_err(|_| WorkspaceError::Read)?;
        Ok(self.roster_from_people(
            roster.as_ref(),
            crate::group_mobile::load_store_nostr_keypair(&store)
                .map(|key| key.npub())
                .as_deref(),
        ))
    }

    pub fn issue_invite(&self, name: String) -> Result<String, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        self.peer
            .issue(&mut store, Some(&name))
            .map_err(|_| WorkspaceError::ApprovalRequired)
    }

    pub fn set_display_name(&self, name: String) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.set_display_name(store, &name)
            })
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn set_avatar(&self, bytes: Option<Vec<u8>>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.set_avatar(store, bytes.as_deref())
            })
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn remove_member(&self, person_id: String) -> Result<(), WorkspaceError> {
        if crate::nostr_identity::is_valid_npub(&person_id) {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            let caller_npub =
                crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
            return store
                .with_local_origin(Some(self.origin_id), |store| {
                    group::remove_member_npub(
                        store,
                        Some(self.peer.endpoint_id()),
                        caller_npub.as_deref(),
                        &person_id,
                    )
                })
                .map_err(|_| WorkspaceError::Save);
        }
        let uuid = Uuid::parse_str(&person_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.remove_member(store, uuid)
            })
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn set_member_hidden(&self, person_id: String, hidden: bool) -> Result<(), WorkspaceError> {
        let uuid = Uuid::parse_str(&person_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.set_member_hidden(store, uuid, hidden)
            })
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn upsert_virtual_member(
        &self,
        stable_key: String,
        name: String,
        detail: Option<String>,
    ) -> Result<PeerPerson, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let person = store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer
                    .upsert_virtual_member(store, &stable_key, &name, detail.as_deref())
            })
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(PeerPerson {
            id: person.id.to_string(),
            name: person.name,
            detail: person.detail,
            active: true,
            hidden: false,
            avatar: None,
            endpoints: Vec::new(),
        })
    }

    pub fn current_person_id(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        self.peer
            .current_person_id(&store)
            .map(|id| id.map(|uuid| uuid.to_string()))
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn set_device_metadata(
        &self,
        device_id: String,
        device_name: String,
        device_class: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let uuid = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let changed = store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer
                    .set_device_metadata(store, uuid, &device_name, device_class.as_deref())
            })
            .map_err(|_| WorkspaceError::Save)?;
        if changed {
            self.peer.nudge_sync();
        }
        Ok(())
    }

    pub fn linked_devices(&self) -> Result<Vec<PeerDevice>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        collect_linked_devices(&store, self.peer.endpoint_id()).map_err(|_| WorkspaceError::Read)
    }

    pub fn remove_device(
        &self,
        device_id: Option<String>,
        endpoint: Option<String>,
    ) -> Result<bool, WorkspaceError> {
        let parsed_id = device_id
            .as_deref()
            .map(Uuid::parse_str)
            .transpose()
            .map_err(|_| WorkspaceError::Save)?;
        let parsed_ep = endpoint
            .as_deref()
            .map(str::parse::<iroh::EndpointId>)
            .transpose()
            .map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let removed = store
            .with_local_origin(Some(self.origin_id), |store| {
                self.peer.remove_device(store, parsed_id, parsed_ep)
            })
            .map_err(|_| WorkspaceError::Save)?;
        if removed {
            self.peer.nudge_sync();
        }
        Ok(removed)
    }

    pub fn enroll_paired(
        &self,
        secret_key: Vec<u8>,
        people_snapshot: Vec<u8>,
        device_id: String,
        device_name: String,
        device_class: Option<String>,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let key_bytes: [u8; 32] = secret_key
            .try_into()
            .map_err(|_| WorkspaceError::InvalidInvite)?;
        let parsed_id = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .enroll_paired(
                &mut store,
                key_bytes,
                &people_snapshot,
                parsed_id,
                &device_name,
                device_class.as_deref(),
                local_fixture,
            )
            .map_err(|_| WorkspaceError::Save)
    }

    pub async fn enroll(&self, token: String, local_fixture: bool) -> Result<(), WorkspaceError> {
        self.peer.enroll(&self.store, &token, local_fixture).await
    }

    pub async fn synchronize(&self) -> Result<(), WorkspaceError> {
        self.peer.synchronize(self.store.clone()).await
    }

    pub async fn start_sync(&self) -> Result<(), WorkspaceError> {
        self.peer.start_sync(self.store.clone()).await
    }

    pub fn sync_snapshot(&self) -> PeerSyncSnapshot {
        let mut snapshot = self.peer.sync.snapshot();
        if let Ok(complete) = read_initial_sync_complete(&self.store, self.peer.endpoint_id()) {
            snapshot.is_initial_sync_complete = complete;
        }
        snapshot
    }

    pub fn commit_seq(&self) -> u64 {
        self.commit_rx.borrow().commit_seq
    }

    pub async fn subscribe_commit_revisions(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        let mut rx = self.commit_rx.clone();
        let mut last_seq = rx.borrow_and_update().commit_seq;
        let store = Arc::clone(&self.store);
        let origin_id = self.origin_id;
        let handle = tokio::spawn(async move {
            while rx.changed().await.is_ok() {
                let current_seq = rx.borrow_and_update().commit_seq;
                if current_seq <= last_seq {
                    continue;
                }
                let has_external = store
                    .lock()
                    .ok()
                    .and_then(|guard| {
                        guard
                            .has_external_workspace_commit_since(last_seq, origin_id)
                            .ok()
                    })
                    .unwrap_or(false);
                last_seq = current_seq;
                if has_external {
                    observer.on_revision(current_seq);
                }
            }
            observer.on_closed(crate::subscription::StreamCloseReason::Ended);
        });
        crate::subscription::StreamSubscription::from_abort_handle(handle.abort_handle())
    }

    pub async fn subscribe_sync_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.sync.subscribe(),
            |snapshot| snapshot.revision,
            observer,
        )
    }

    pub fn nudge_sync(&self) {
        self.peer.nudge_sync();
    }

    pub fn note_download(&self) -> Result<Option<PeerNoteDownload>, WorkspaceError> {
        self.read_note_download().map_err(|_| WorkspaceError::Read)
    }

    pub async fn pause(&self) {
        self.peer.pause().await;
    }

    pub fn set_open_note(
        &self,
        note_id: Option<String>,
        name: String,
        editing: bool,
        selection_start: Option<u32>,
        selection_end: Option<u32>,
    ) {
        let room = note_id
            .as_deref()
            .and_then(|id| Uuid::parse_str(id).ok())
            .map(crate::workspace::note_room);
        self.peer
            .presence
            .edit(room, &name, editing, selection_start, selection_end);
    }

    pub fn update_presence_selection(&self, start: Option<u32>, end: Option<u32>) {
        self.peer.presence.select(start, end);
    }

    pub async fn start_presence(&self) -> Result<(), WorkspaceError> {
        self.peer.start_presence(self.store.clone()).await
    }

    pub async fn subscribe_presence_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.presence.subscribe_visible(),
            |(revision, _)| *revision,
            observer,
        )
    }

    pub fn collaborators(&self) -> Vec<PeerPresence> {
        self.peer.presence.visible()
    }

    pub async fn subscribe_group_presence_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.presence.subscribe_group_summary(),
            |(revision, _)| *revision,
            observer,
        )
    }

    pub fn group_presence(&self) -> Result<Vec<PeerNotePresence>, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let catalog = store.file_catalog().map_err(|_| WorkspaceError::Read)?;
        let summaries = self.peer.presence.group_summaries();
        Ok(Self::active_presence(&catalog, summaries))
    }

    pub fn publish_external_presence(
        &self,
        path: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        ttl_secs: u64,
    ) -> Result<(), WorkspaceError> {
        let room = self
            .note_room(&path)
            .map_err(|_| WorkspaceError::Read)?
            .ok_or(WorkspaceError::Read)?;
        self.peer
            .presence
            .publish_external(
                room,
                system,
                id,
                name,
                activity,
                Duration::from_secs(ttl_secs.max(1)),
            )
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn clear_external_presence(
        &self,
        path: String,
        system: String,
        id: String,
    ) -> Result<bool, WorkspaceError> {
        let Some(room) = self.note_room(&path).map_err(|_| WorkspaceError::Read)? else {
            return Ok(false);
        };
        Ok(self.peer.presence.clear_external(&room, &system, &id))
    }

    pub fn notes(&self) -> Result<Vec<PeerNote>, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let catalog = store.file_catalog()?;
            let context = self.property_read_context_preloaded(&store)?;
            self.read_notes_from_rooms(
                &mut store,
                &context,
                catalog
                    .active()
                    .map(|note| (note.room.as_str(), &note.path)),
            )
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Reads a note's markdown directly from SQLite (`local_drafts` first, then `search_catalog`
    /// + `search_note.markdown`) without decoding any `LoroDoc`.
    /// Accepts either a storage path (e.g. `"Projects/Spiti.md"`) or a logical path
    /// (e.g. `"/Projects/Spiti"`).
    pub fn read_note_markdown(&self, raw_path: String) -> Result<Option<String>, WorkspaceError> {
        (|| -> Result<Option<String>> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let exact_storage = WorkspacePath::parse(&raw_path).ok();
            if let Some(path) = &exact_storage
                && let Some(draft) = store.read_draft(path)?
            {
                return Ok(Some(draft.markdown));
            }

            let catalog = store.file_catalog()?;
            if let Some(path) = &exact_storage
                && let Some(entry) = catalog.exact(path)
            {
                return store.read_note_markdown(&entry.room);
            }

            if let Ok(logical) = LogicalPath::parse_identity(&raw_path) {
                if let Ok(path) = logical.storage_path_for_create()
                    && let Some(draft) = store.read_draft(&path)?
                {
                    return Ok(Some(draft.markdown));
                }
                if let Some(entry) = catalog
                    .resolver()
                    .resolve_existing(&logical)
                    .and_then(|path| catalog.exact(&path))
                {
                    return store.read_note_markdown(&entry.room);
                }
            }

            if let Ok(path) = WorkspacePath::parse_normalized(&raw_path) {
                if let Some(draft) = store.read_draft(&path)? {
                    return Ok(Some(draft.markdown));
                }
                if let Some(entry) = catalog.exact(&path) {
                    return store.read_note_markdown(&entry.room);
                }
            }

            Ok(None)
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Captures the editor's exact-open inventory and the admitted discovery paths together.
    pub fn local_editor_snapshot(&self) -> Result<PeerWorkspaceSnapshot, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let files = store.file_catalog()?;
            let context = self.property_read_context_preloaded(&store)?;
            let mut notes = self.read_notes_from_rooms(
                &mut store,
                &context,
                files
                    .editor_notes()
                    .map(|note| (note.room.as_str(), &note.path)),
            )?;
            for draft in store.list_drafts()? {
                notes.push(self.local_draft_to_peer_note(&context, &draft));
            }
            Ok(PeerWorkspaceSnapshot {
                notes,
                visibility: PeerFileVisibility::from(&files),
                roster: self
                    .roster_from_people(context.people.as_ref(), context.local_npub.as_deref()),
                property_types: context.property_types,
                unavailable_property_keys: self.plugin_registry().unavailable_note_properties(),
            })
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    pub fn file_visibility(&self) -> Result<PeerFileVisibility, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let files = store.file_catalog()?;
            Ok(PeerFileVisibility::from(&files))
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Read the committed note revisions and any changed discovery scope after a local write.
    pub fn refresh_written_notes(
        &self,
        paths: Vec<String>,
        previous: HashMap<String, String>,
    ) -> Result<PeerNoteRefresh, WorkspaceError> {
        (|| -> Result<_> {
            let paths = paths
                .iter()
                .map(|path| WorkspacePath::parse(path))
                .collect::<Result<Vec<_>>>()?;
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let context = self.property_read_context(&store)?;
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            let mut rooms = Vec::new();
            let mut drafts = Vec::new();
            for path in &paths {
                if let Ok(entry) = published_note_entry_in_catalog(&store, &catalog, path) {
                    rooms.push((format!("note/{}", entry.document), path));
                } else if let Some(draft) = store.read_draft(path)? {
                    drafts.push(draft);
                } else {
                    anyhow::bail!("a written note is no longer available");
                }
            }
            let mut notes = self.read_notes_from_rooms(
                &mut store,
                &context,
                rooms.iter().map(|(room, path)| (room.as_str(), *path)),
            )?;
            for draft in &drafts {
                notes.push(self.local_draft_to_peer_note(&context, draft));
            }
            anyhow::ensure!(
                notes.len() == paths.len(),
                "a written note is no longer available"
            );
            let scope_changed = notes.iter().any(|note| {
                previous.get(&note.path).is_none_or(|old| {
                    crate::search_index::note_is_directly_archived(old)
                        != crate::search_index::note_is_directly_archived(&note.markdown)
                })
            });
            let visibility = if scope_changed {
                Some(PeerFileVisibility::from(&store.file_catalog()?))
            } else {
                None
            };
            Ok(PeerNoteRefresh { notes, visibility })
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    pub fn save_note(
        &self,
        path: String,
        markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes(&[(path, markdown)])
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn note_edit_snapshot(&self, path: String) -> Result<PeerNoteEditSnapshot, WorkspaceError> {
        (|| -> Result<_> {
            let path = WorkspacePath::parse(&path)?;
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("store unavailable"))?;
            if let Ok(entry) = published_note_entry(&store, &path) {
                let checkpoint = store.load(&format!("note/{}", entry.document))?;
                return Ok(editor_note_snapshot(entry.document, &checkpoint.document));
            }
            if let Some(draft) = store.read_draft(&path)? {
                return Ok(local_draft_edit_snapshot(&draft.markdown));
            }
            anyhow::bail!("note no longer exists")
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Apply the user's edit to the source they saw, then merge those operations
    /// into the latest note. A remote insert remains independent of a deletion
    /// of text that was visible to the editor.
    pub fn apply_note_edit(
        &self,
        path: String,
        snapshot: PeerNoteEditSnapshot,
        markdown: String,
    ) -> Result<PeerNoteEditResult, WorkspaceError> {
        self.apply_note_edit_inner(&path, snapshot, &markdown)
            .map_err(|_| WorkspaceError::Save)
    }

    /// Commits an editor draft only if the existing note still matches its base.
    pub fn save_note_if_unchanged(
        &self,
        path: String,
        expected_markdown: String,
        markdown: String,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(path, markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[(
                    &writes[0].0,
                    NoteWriteCondition::Unchanged(&expected_markdown),
                )],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    pub fn delete_note_if_unchanged(
        &self,
        path: String,
        expected_markdown: String,
    ) -> Result<bool, WorkspaceError> {
        let (deleted, _) = self
            .save_notes_inner(
                &[],
                std::slice::from_ref(&path),
                None,
                &[(&path, NoteWriteCondition::Unchanged(&expected_markdown))],
            )
            .map_err(|_| WorkspaceError::Save)?;
        if deleted {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            let _ = workspace_ops::reconcile_deleted_layout_paths(
                &mut store,
                self.folder.as_deref(),
                std::slice::from_ref(&path),
            );
        }
        Ok(deleted)
    }

    pub fn solely_linked_notes(&self, source: String) -> Result<Vec<String>, WorkspaceError> {
        let source = WorkspacePath::parse(&source).map_err(|_| WorkspaceError::Read)?;
        let mut reader = {
            let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            store.open_reader().map_err(|_| WorkspaceError::Read)?
        };
        let paths = reader
            .with_read_transaction(|snapshot| {
                workspace_ops::solely_linked_notes(snapshot, &source, None)
            })
            .map_err(|_| WorkspaceError::Read)?;
        Ok(paths
            .into_iter()
            .map(|path| path.as_str().to_owned())
            .collect())
    }

    /// Save the source edit and tombstone its former destination in one checkpoint write.
    pub fn delete_linked_note(
        &self,
        source: String,
        source_base: PeerNoteEditSnapshot,
        updated_source: String,
        target: String,
        target_base: PeerNoteEditSnapshot,
    ) -> Result<bool, WorkspaceError> {
        let source_path = WorkspacePath::parse(&source).map_err(|_| WorkspaceError::Save)?;
        let writes = [(source, updated_source)];
        let (saved, _) = self
            .save_notes_inner(
                &writes,
                std::slice::from_ref(&target),
                None,
                &[
                    (&writes[0].0, NoteWriteCondition::EditorBase(&source_base)),
                    (&target, NoteWriteCondition::EditorBase(&target_base)),
                    (
                        &target,
                        NoteWriteCondition::ExclusiveLink {
                            source: &source_path,
                            replacement: &writes[0].1,
                        },
                    ),
                ],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(saved)
    }

    pub fn create_note_if_absent(
        &self,
        path: String,
        markdown: String,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(path, markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[(&writes[0].0, NoteWriteCondition::Missing)],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    /// Create a local-only draft stored in SQLite `local_drafts`, hidden from Loro, sync,
    /// discovery, disk projection, and hooks until published.
    pub fn create_draft(
        &self,
        directory: String,
        explicit_path: Option<String>,
        fallback_slug: String,
        initial_markdown: String,
    ) -> Result<PeerNote, WorkspaceError> {
        (|| -> Result<PeerNote> {
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not create draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            let mut existing: HashSet<String> = catalog
                .entries()
                .map(|entry| entry.path.comparison_key())
                .collect();
            for draft in store.list_drafts()? {
                if let Ok(wp) = WorkspacePath::parse(&draft.path) {
                    existing.insert(wp.comparison_key());
                }
            }
            let explicit = explicit_path
                .as_deref()
                .map(WorkspacePath::parse_normalized)
                .transpose()?;
            let dir = explicit
                .as_ref()
                .map(WorkspacePath::parent_dir)
                .unwrap_or(directory.trim_matches('/'));
            let slug = if fallback_slug.is_empty() {
                "note"
            } else {
                fallback_slug.as_str()
            };
            let path = match &explicit {
                Some(path) if !existing.contains(&path.comparison_key()) => path.clone(),
                _ => WorkspacePath::parse_normalized(
                    &crate::workspace_path::select_note_storage_path(dir, slug, &existing),
                )?,
            };
            if let Some(folder) = &self.folder {
                folder.validate_writable_note(&path, &initial_markdown)?;
            }
            let draft = store.save_draft(&path, &initial_markdown, unix_timestamp_ms())?;
            let context = self.property_read_context(&store)?;
            Ok(self.local_draft_to_peer_note(&context, &draft))
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    /// Publish an existing local draft into `CATALOG_ROOM`, optionally renaming it to
    /// `preferred_slug`, then remove it from `local_drafts`.
    pub fn publish_draft(
        &self,
        raw_path: String,
        preferred_slug: Option<String>,
    ) -> Result<PeerPublishedDraft, WorkspaceError> {
        (|| -> Result<PeerPublishedDraft> {
            let path = WorkspacePath::parse(&raw_path)?;
            let mut store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not publish draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let draft = store
                .read_draft(&path)?
                .context("draft note no longer exists")?;
            let draft_path = WorkspacePath::parse(&draft.path)?;
            ensure!(draft_path == path, "draft note path changed");
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let mut existing_keys: HashSet<String> = catalog
                .entries()
                .map(|item| item.path.comparison_key())
                .collect();
            let publishing_key = draft_path.comparison_key();
            for other in store.list_drafts()? {
                if let Ok(other_wp) = WorkspacePath::parse(&other.path) {
                    let key = other_wp.comparison_key();
                    if key != publishing_key {
                        existing_keys.insert(key);
                    }
                }
            }
            let final_path = if let Some(slug) = preferred_slug
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                WorkspacePath::parse_normalized(&crate::workspace_path::select_note_storage_path(
                    draft_path.parent_dir(),
                    slug,
                    &existing_keys,
                ))?
            } else if existing_keys.contains(&draft_path.comparison_key()) {
                let stem = draft_path
                    .as_str()
                    .rsplit('/')
                    .next()
                    .unwrap_or("note")
                    .strip_suffix(".md")
                    .unwrap_or("note");
                WorkspacePath::parse_normalized(&crate::workspace_path::select_note_storage_path(
                    draft_path.parent_dir(),
                    stem,
                    &existing_keys,
                ))?
            } else {
                draft_path.clone()
            };
            if let Some(folder) = &self.folder {
                folder.validate_writable_note(&final_path, &draft.markdown)?;
            }
            let id = Uuid::new_v4();
            catalog.insert(&catalog_doc.document, id, &final_path)?;
            let room = format!("note/{id}");
            let checkpoint = store.load(&room)?;
            let now_ms = unix_timestamp_ms();
            let note_map = checkpoint.document.get_map("note");
            note_map.insert("created", true)?;
            note_map.insert("created_at_ms", now_ms)?;
            note_map.insert("updated_at_ms", now_ms)?;
            let creator_npub = crate::group_mobile::load_store_nostr_keypair(&store)
                .map(|k| k.npub())
                .or_else(|| {
                    people.as_ref().and_then(|p| {
                        p.npub_for_endpoint(&self.peer.endpoint_id())
                            .map(str::to_owned)
                    })
                });
            if let Some(npub) = creator_npub {
                note_map.insert("created_by", npub)?;
            }
            checkpoint
                .document
                .get_text("content")
                .update(&draft.markdown, Default::default())
                .context("write published draft markdown")?;
            checkpoint.document.commit();
            let (published_markdown, extra_reconciled, applied) = store.with_local_origin(
                Some(self.origin_id),
                |store| -> Result<(String, Vec<PeerNoteWrite>, Vec<(WorkspacePath, String)>)> {
                    let mut extra_reconciled: Vec<PeerNoteWrite> = Vec::new();
                    let mut published_markdown = draft.markdown.clone();
                    if let Some(folder) = &self.folder {
                        FolderProjection::new(store, folder).commit_editor_note_and_delete_draft(
                            &room,
                            &final_path,
                            &checkpoint,
                            &[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)],
                            &draft_path,
                        )?;
                        if let Ok(projected) = store.load(&room) {
                            let after = crate::workspace::read_note_content(&projected.document);
                            if after != published_markdown {
                                published_markdown = after.clone();
                                extra_reconciled.push(PeerNoteWrite {
                                    path: final_path.as_str().to_owned(),
                                    markdown: after,
                                });
                            }
                        }
                    } else {
                        store.save_all_and_delete_draft(
                            &[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)],
                            &draft_path,
                        )?;
                    }
                    let planned = crate::workspace_ops::plan_checked_sync_updates(
                        store,
                        &[(final_path.clone(), None, published_markdown.clone())],
                        &std::collections::BTreeMap::new(),
                    )?;
                    let applied = crate::workspace_ops::apply_checked_sync_updates(
                        store,
                        self.folder.as_deref(),
                        &planned,
                    )?;
                    Ok((published_markdown, extra_reconciled, applied))
                },
            )?;
            let _ = published_markdown;
            let mut updated_backlinks = extra_reconciled;
            for (p, md) in applied {
                updated_backlinks.push(PeerNoteWrite {
                    path: p.as_str().to_owned(),
                    markdown: md,
                });
            }
            let files = store.file_catalog()?;
            let visibility = PeerFileVisibility::from(&files);
            let context = self.property_read_context(&store)?;
            let mut notes =
                self.read_notes_from_rooms(&mut store, &context, [(room.as_str(), &final_path)])?;
            let note = notes.pop().context("published note unavailable")?;
            Ok(PeerPublishedDraft {
                note,
                visibility,
                updated_backlinks,
            })
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    /// Discard a local-only draft at `raw_path` without touching `CATALOG_ROOM`,
    /// published notes, or folder assets.
    pub fn discard_draft(&self, raw_path: String) -> Result<(), WorkspaceError> {
        (|| -> Result<()> {
            let path = WorkspacePath::parse(&raw_path)?;
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not discard draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            store.discard_draft(&path)?;
            Ok(())
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    pub fn create_linked_note_if_unchanged(
        &self,
        parent: PeerNoteWrite,
        expected_parent: String,
        child: PeerNoteWrite,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(parent.path, parent.markdown), (child.path, child.markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[
                    (
                        &writes[0].0,
                        NoteWriteCondition::Unchanged(&expected_parent),
                    ),
                    (&writes[1].0, NoteWriteCondition::Missing),
                ],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    pub fn mark_note_saved(&self, path: String) -> Result<(), WorkspaceError> {
        self.mark_note_saved_inner(&path)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn restore_note(
        &self,
        path: String,
        markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes_with_message(&[(path, markdown)], &[], Some(RESTORE_COMMIT_MESSAGE))
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn save_note_with_agent_session(
        &self,
        path: String,
        markdown: String,
        session_id: String,
        session_title: Option<String>,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        let message = history::format_agent_session_message(&session_id, session_title.as_deref());
        let (_, updated_backlinks) = self
            .save_note_write_plan(&[(path, markdown)], &[], Some(&message), &[], None)
            .map_err(|_| WorkspaceError::Save)?;
        Ok(updated_backlinks)
    }

    pub fn note_changes(&self, path: String) -> Result<Vec<PeerNoteChange>, WorkspaceError> {
        self.read_note_changes(&path)
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn save_linked_note(
        &self,
        parent: String,
        parent_markdown: String,
        child: String,
        child_markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes(&[(child, child_markdown), (parent, parent_markdown)])
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn apply_workspace_changes(
        &self,
        writes: Vec<PeerNoteWrite>,
        deletes: Vec<String>,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        let pairs: Vec<(String, String)> = writes
            .into_iter()
            .map(|entry| (entry.path, entry.markdown))
            .collect();
        let backlinks = self
            .save_and_delete_notes(&pairs, &deletes)
            .map_err(|_| WorkspaceError::Save)?;
        if !deletes.is_empty() {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            let _ = store.with_local_origin(Some(self.origin_id), |store| {
                workspace_ops::reconcile_deleted_layout_paths(
                    store,
                    self.folder.as_deref(),
                    &deletes,
                )
            });
        }
        Ok(backlinks)
    }

    pub fn list_assets(&self) -> Result<Vec<PeerAssetMeta>, WorkspaceError> {
        self.read_asset_metas().map_err(|_| WorkspaceError::Read)
    }

    pub fn local_asset_path(&self, path: String) -> Result<Option<String>, WorkspaceError> {
        self.resolve_local_asset_path(&path)
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn import_asset_from_file(
        &self,
        src_file_path: String,
        target_asset_path: String,
    ) -> Result<PeerAssetMeta, WorkspaceError> {
        self.import_asset_file(&src_file_path, &target_asset_path)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn move_note_tree(
        &self,
        source_note_path: String,
        source_dir: Option<String>,
        is_directory: bool,
        dest_dir: String,
    ) -> Result<PeerWorkspaceMoveResult, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let outcome = store
            .with_local_origin(Some(self.origin_id), |store| {
                workspace_ops::move_note_tree(
                    store,
                    self.folder.as_deref(),
                    &source_note_path,
                    source_dir.as_deref(),
                    is_directory,
                    &dest_dir,
                )
            })
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerWorkspaceMoveResult {
            primary_new_path: outcome.primary_new_path,
            note_mapping: outcome.note_mapping.into_iter().collect(),
            asset_mapping: outcome.asset_mapping.into_iter().collect(),
        })
    }

    pub fn delete_notes_with_assets(&self, paths: Vec<String>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                workspace_ops::delete_notes_with_assets(store, self.folder.as_deref(), &paths)
            })
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn folder_icon_assets(&self) -> Result<HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        workspace_ops::folder_icon_assets(&store)
            .map(|m| m.into_iter().collect())
            .map_err(|_| WorkspaceError::Read)
    }
}

impl LocalNotes {
    /// Publishes a local plugin sidecar write to `SyncHub.plugin_data_revision` so
    /// co-hosted UI observers drain scoped plugin changes without triggering a full workspace reload.
    pub fn notify_local_plugin_data_changed(&self) {
        self.peer.sync.note_local_plugin_data(&self.store);
    }

    fn current_person_key(&self, people: Option<&People>) -> Result<String, WorkspaceError> {
        match people {
            Some(people) => Ok(people
                .active_peer(&self.peer.endpoint_id())
                .and_then(|peer| peer.person)
                .ok_or(WorkspaceError::ApprovalRequired)?
                .to_string()
                .to_ascii_uppercase()),
            None => Ok("local".to_owned()),
        }
    }

    fn update_path_settings(
        &self,
        requested_path: SettingsPath,
        update: impl FnOnce(
            &CheckpointStore,
            &[SettingsEntry],
            Option<&People>,
        ) -> Result<
            Option<serde_json::Map<String, serde_json::Value>>,
            WorkspaceError,
        >,
    ) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings_locked(&mut store, requested_path, update)
    }

    fn update_path_settings_locked(
        &self,
        store: &mut CheckpointStore,
        requested_path: SettingsPath,
        update: impl FnOnce(
            &CheckpointStore,
            &[SettingsEntry],
            Option<&People>,
        ) -> Result<
            Option<serde_json::Map<String, serde_json::Value>>,
            WorkspaceError,
        >,
    ) -> Result<(), WorkspaceError> {
        let people = GroupMobile::people(store).map_err(|_| WorkspaceError::Save)?;
        if let Some(people) = &people
            && !people.is_active_peer(&self.peer.endpoint_id())
        {
            return Err(WorkspaceError::ApprovalRequired);
        }

        let key = requested_path.comparison_key();
        let catalog_doc = store
            .load(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Save)?;
        let catalog =
            SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Save)?;
        let matching: Vec<_> = catalog
            .entries()
            .filter(|entry| entry.path.comparison_key() == key)
            .collect();

        let map = update(store, &matching, people.as_ref())?;
        store
            .with_local_origin(Some(self.origin_id), |store| {
                crate::workspace_ops::write_settings_for_path(
                    store,
                    self.folder.as_deref(),
                    requested_path,
                    map,
                )
            })
            .map_err(|_| WorkspaceError::Save)
    }

    fn read_settings_claims(
        store: &CheckpointStore,
        entries: &[SettingsEntry],
        require_all: bool,
    ) -> Result<serde_json::Map<String, serde_json::Value>, WorkspaceError> {
        crate::workspace_ops::read_settings_claims(store, entries, require_all)
            .map_err(|_| WorkspaceError::Read)
    }

    fn read_note_download(&self) -> Result<Option<PeerNoteDownload>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read note download"))?;
        read_note_download_locked(&store)
    }

    /// Return the original invitation for a recipient label on retry.
    pub fn issue_named_invite_once(&self, name: &str) -> Result<String> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        group::issue_named_once(&mut store, self.peer.endpoint_id(), name)?.encode()
    }

    /// Configures this workspace store with a plain-text Nostr `nsec` and returns its `npub`.
    pub fn set_nostr_nsec(&self, nsec: &str) -> Result<String> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        crate::group_mobile::save_store_nostr_nsec(&mut store, &kp.nsec())?;
        Ok(kp.npub())
    }

    /// Returns this store's configured `npub`, if any.
    pub fn nostr_npub(&self) -> Result<Option<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        Ok(crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub()))
    }

    /// Creates a new Nostr-identity group owned by `nsec` (plain-text) with zero `FolderPeer`s.
    pub fn create_group_with_nostr(
        &self,
        name: &str,
        display_name: &str,
        nsec: &str,
        local_fixture: bool,
    ) -> Result<group::Group> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        crate::group_mobile::save_store_nostr_nsec(&mut store, &kp.nsec())?;
        if local_fixture {
            store.set_setting(crate::group_mobile::LOCAL_FIXTURE, b"1")?;
        }
        group::create_with_nostr(
            &mut store,
            name,
            self.peer.endpoint_id(),
            &kp.npub(),
            display_name,
        )
    }

    /// Adds or re-admits a Nostr member (`npub`) to the group.
    pub fn add_nostr_member(
        &self,
        target_npub: &str,
        name: &str,
        detail: Option<&str>,
        is_agent: bool,
    ) -> Result<group::NostrMember> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        let caller_npub = crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
        group::add_member_npub(
            &mut store,
            Some(self.peer.endpoint_id()),
            caller_npub.as_deref(),
            target_npub,
            name,
            detail,
            is_agent,
        )
    }

    /// Removes (deactivates) a Nostr member (`npub`) while preserving their profile for history.
    pub fn remove_nostr_member(&self, target_npub: &str) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        let caller_npub = crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
        group::remove_member_npub(
            &mut store,
            Some(self.peer.endpoint_id()),
            caller_npub.as_deref(),
            target_npub,
        )
    }

    /// Joins an existing Nostr-identity group over Iroh using `SignedJoinAuth` + 2-pass `PEOPLE_ROOM`.
    pub async fn join_group_with_nostr(
        &self,
        group_id: Uuid,
        nsec: &str,
        contact: iroh::EndpointAddr,
        local_fixture: bool,
    ) -> Result<()> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        self.peer
            .join_with_nostr(&self.store, group_id, &kp, contact, local_fixture)
            .await
    }

    /// Safely backfills `created_by` on historical notes missing it, using a metadata-only
    /// commit message ignored alongside `USER_SAVE_COMMIT_MESSAGE` so `updated_by` and unseen
    /// indicators are never clobbered.
    pub fn backfill_created_by(&self, fallback_npub: &str) -> Result<u32> {
        let canonical = crate::nostr_identity::normalize_npub(fallback_npub)
            .ok_or_else(|| anyhow::anyhow!("invalid fallback npub"))?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(0);
        }
        let people = GroupMobile::people(&store)?;
        let local_author = store.author();
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let mut updated = 0u32;
        for entry in catalog.entries() {
            let room = format!("note/{}", entry.document);
            if !store.has_document(&room)? {
                continue;
            }
            let cp = store.load(&room)?;
            let existing = match cp.document.get_map("note").get("created_by") {
                Some(loro::ValueOrContainer::Value(loro::LoroValue::String(s)))
                    if !s.trim().is_empty() =>
                {
                    Some(s)
                }
                _ => None,
            };
            if existing.is_none() {
                // Only stamp `fallback_npub` when the note's original creator cannot already be
                // resolved to a known `npub` from history, so we never overwrite another member's
                // historical notes.
                let meta = crate::history::extract_note_metadata(
                    &cp.document,
                    local_author,
                    Some(self.peer.endpoint_id()),
                    people.as_ref(),
                );
                let creator_to_stamp = meta
                    .created_by_id
                    .as_deref()
                    .and_then(crate::nostr_identity::normalize_npub)
                    .unwrap_or_else(|| canonical.clone());
                cp.document
                    .get_map("note")
                    .insert("created_by", creator_to_stamp)?;
                cp.document
                    .set_next_commit_message(crate::history::METADATA_BACKFILL_COMMIT_MESSAGE);
                cp.document.commit();
                store.save(&room, &cp)?;
                updated += 1;
            }
        }
        Ok(updated)
    }

    /// Start accepting peer connections and wait for the public relay.
    pub async fn wait_for_relay(&self) -> Result<()> {
        self.peer.wait_for_relay(self.store.clone()).await
    }

    /// Returns the currently bound local Iroh `EndpointAddr` (for loopback fixtures & link QRs).
    pub async fn local_endpoint_addr(&self) -> Option<iroh::EndpointAddr> {
        self.peer.local_endpoint_addr().await
    }

    pub fn from_store(store: Arc<Mutex<CheckpointStore>>) -> Result<Self> {
        Self::from_store_with_folder(store, None)
    }

    pub fn from_store_with_folder(
        store: Arc<Mutex<CheckpointStore>>,
        folder: Option<Arc<MarkdownRoot>>,
    ) -> Result<Self> {
        let peer = {
            let mut checkpoint = store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not open notes"))?;
            checkpoint.ensure_search_index_populated()?;
            let blobs = checkpoint.blob_store().clone();
            let peer = GroupMobile::new(&checkpoint, blobs)?;
            let _ = group::register_peer_author(&mut checkpoint, peer.endpoint_id());
            peer
        };
        Ok(Self::build_local_notes(
            store,
            Arc::new(peer),
            folder,
            Arc::new(crate::plugins::PluginRegistry::from_compiled()),
            Arc::new(crate::local_settings::LocalSettingsIndex::new()),
        ))
    }

    pub fn issue_folder_invite(&self) -> Result<String> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        self.peer.issue(&mut store, None)
    }

    pub fn people_file(&self) -> Result<Option<PeopleFile>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        Ok(GroupMobile::people(&store)?.map(|people| people.file()))
    }

    pub fn replace_people_file(&self, file: PeopleFile) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        let checkpoint = store.load(PEOPLE_ROOM)?;
        People::load(&checkpoint.document)?.replace_file(&checkpoint.document, file)?;
        store.save(PEOPLE_ROOM, &checkpoint)
    }

    fn note_room(&self, path: &str) -> Result<Option<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read notes"))?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        Ok(catalog
            .entries()
            .find(|entry| entry.path.as_str() == path)
            .map(|entry| format!("note/{}", entry.document)))
    }

    pub(crate) fn active_presence(
        catalog: &crate::checkpoint::FileCatalog,
        summaries: Vec<crate::presence::NotePresenceSummary>,
    ) -> Vec<PeerNotePresence> {
        if summaries.is_empty() {
            return Vec::new();
        }
        let notes: HashMap<_, _> = catalog
            .active()
            .map(|note| (note.room.as_str(), &note.path))
            .collect();
        summaries
            .into_iter()
            .filter_map(|summary| {
                let path = notes.get(summary.room.as_str())?.as_str().to_owned();
                Some(PeerNotePresence::from_summary(path, &summary))
            })
            .collect()
    }

    fn local_draft_to_peer_note(
        &self,
        context: &PropertyReadContext,
        draft: &crate::checkpoint::LocalDraft,
    ) -> PeerNote {
        let content_hash = blake3::hash(draft.markdown.as_bytes()).to_hex().to_string();
        let meta = history::NoteMetadata {
            created_at_ms: draft.updated_at_ms,
            updated_at_ms: draft.updated_at_ms,
            created_by_id: None,
            created_by_name: None,
            updated_by_id: None,
            updated_by_name: None,
        };
        let properties = crate::property_schema::resolve_note_properties(
            &draft.markdown,
            &HashMap::new(),
            HashMap::new(),
            &meta,
            self.plugin_registry(),
            &context.property_types,
        );
        PeerNote {
            path: draft.path.clone(),
            markdown: draft.markdown.clone(),
            is_draft: true,
            created_at_ms: draft.updated_at_ms,
            updated_at_ms: draft.updated_at_ms,
            created_by_id: None,
            created_by_name: None,
            updated_by_id: None,
            updated_by_name: None,
            note_id: String::new(),
            remote_version: String::new(),
            content_hash,
            edit_base: Arc::new(PeerNoteEditBase {
                note_id: Uuid::nil(),
                version: loro::VersionVector::default(),
            }),
            resolved_properties: properties.values,
        }
    }

    fn read_notes_from_rooms<'a>(
        &self,
        store: &mut CheckpointStore,
        context: &PropertyReadContext,
        rooms: impl IntoIterator<Item = (&'a str, &'a WorkspacePath)>,
    ) -> Result<Vec<PeerNote>> {
        store.ensure_search_index_populated()?;
        let room_entries: Vec<(&'a str, &'a WorkspacePath)> = rooms.into_iter().collect();
        if room_entries.is_empty() {
            return Ok(Vec::new());
        }
        let room_refs: Vec<&str> = room_entries.iter().map(|(room, _)| *room).collect();
        let mut indexed_by_room = store.read_notes_markdown_for_rooms(&room_refs)?;

        let local_author = store.author();
        let local_fork_authors = store.local_fork_authors()?;
        let people = context.people.as_ref();
        let current_member_id = people
            .and_then(|roster| roster.peers.get(&self.peer.endpoint_id()))
            .and_then(|peer| peer.person);
        let local_npub = &context.local_npub;
        let mut available = Vec::with_capacity(room_entries.len());
        for (room, path) in room_entries {
            let (markdown, properties, meta, vv) =
                if let Some(indexed) = indexed_by_room.remove(room) {
                    let (properties, meta) =
                        self.project_indexed_note_properties(store, context, room, &indexed)?;
                    let vv = if indexed.content_oplog_vv.is_empty() {
                        loro::VersionVector::default()
                    } else {
                        loro::VersionVector::decode(&indexed.content_oplog_vv)?
                    };
                    (indexed.markdown, properties, meta, vv)
                } else if store.has_document(room)? {
                    let checkpoint = store.load(room)?;
                    let markdown = checkpoint.document.get_text("content").to_string();
                    let (properties, meta) = self.project_note_properties(
                        store,
                        context,
                        room,
                        &markdown,
                        &checkpoint.document,
                    )?;
                    let vv = crate::history::content_oplog_vv(&checkpoint.document);
                    (markdown, properties, meta, vv)
                } else {
                    continue;
                };
            let note_id =
                Uuid::parse_str(room.strip_prefix("note/").context("invalid note room")?)?;
            let remote_version = crate::workspace::remote_version_token_with_npub(
                &vv,
                local_author,
                &local_fork_authors,
                current_member_id,
                local_npub.as_deref(),
                people,
            );
            let content_hash = blake3::hash(markdown.as_bytes()).to_hex().to_string();
            available.push(PeerNote {
                path: path.as_str().to_owned(),
                markdown,
                is_draft: false,
                created_at_ms: meta.created_at_ms,
                updated_at_ms: meta.updated_at_ms,
                created_by_id: meta.created_by_id,
                created_by_name: meta.created_by_name,
                updated_by_id: meta.updated_by_id,
                updated_by_name: meta.updated_by_name,
                note_id: note_id.to_string(),
                remote_version,
                content_hash,
                edit_base: Arc::new(PeerNoteEditBase {
                    note_id,
                    version: vv,
                }),
                resolved_properties: properties.values,
            });
        }
        Ok(available)
    }

    /// Captures active files, canonical identities, and their properties under one store lock.
    pub fn notes_for_search_request(&self, view_path: Option<&str>) -> Result<SearchNoteSnapshot> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let catalog = store.file_catalog()?;
        let group = self.property_read_context_preloaded(&store)?;
        let roster = self.roster_from_people(group.people.as_ref(), group.local_npub.as_deref());
        let presence = Self::active_presence(&catalog, group.presence.values().cloned().collect());
        let view_definitions = view_path
            .map(|path| {
                crate::view_definition::capture_view_definitions(path, |definition| {
                    store.read_view_definition(&catalog, definition)
                })
            })
            .transpose()?
            .unwrap_or_default();
        let definition_paths: HashSet<_> = view_definitions
            .iter()
            .map(|view| view.path.as_str())
            .collect();
        let candidate_entries: Vec<(&str, &str)> = catalog
            .active()
            .filter_map(|entry| {
                let path = entry.path.as_str();
                (!definition_paths.contains(path)).then_some((entry.room.as_str(), path))
            })
            .collect();
        let room_refs: Vec<&str> = candidate_entries.iter().map(|(room, _)| *room).collect();
        let mut indexed_by_room = store.read_notes_markdown_for_rooms(&room_refs)?;
        let mut notes = Vec::with_capacity(candidate_entries.len());
        for (room, path) in candidate_entries {
            let (markdown, properties, history) =
                if let Some(indexed) = indexed_by_room.remove(room) {
                    let (properties, history) =
                        self.project_indexed_note_properties(&store, &group, room, &indexed)?;
                    (indexed.markdown, properties, history)
                } else {
                    let checkpoint = store.load(room).map_err(|_| WorkspaceError::Read)?;
                    let document = &checkpoint.document;
                    let markdown = document.get_text("content").to_string();
                    let (properties, history) =
                        self.project_note_properties(&store, &group, room, &markdown, document)?;
                    (markdown, properties, history)
                };
            notes.push(SearchNote {
                path: path.to_owned(),
                markdown,
                created_at_ms: history.created_at_ms,
                updated_at_ms: history.updated_at_ms,
                properties: properties.values,
            });
        }
        Ok(SearchNoteSnapshot {
            roster,
            presence,
            property_types: group.property_types,
            unavailable_property_keys: self.plugin_registry().unavailable_note_properties(),
            catalog_mappings: catalog
                .active_paths()
                .map(|path| LogicalPathMapping::from_path(catalog.resolver(), path))
                .collect(),
            view_definitions,
            notes,
        })
    }

    pub fn checkpoint_note_properties(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        room: &str,
        markdown: &str,
        document: &loro::LoroDoc,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        Vec<String>,
        HashMap<String, String>,
    )> {
        let context = self.property_read_context(store)?;
        self.project_note_properties(store, &context, room, markdown, document)
            .map(|(properties, _)| {
                (
                    properties,
                    self.plugin_registry().unavailable_note_properties(),
                    context.property_types,
                )
            })
    }

    pub fn captured_query_context(
        &self,
        context: &PropertyReadContext,
    ) -> (Option<PeerRoster>, HashMap<String, String>, Vec<String>) {
        (
            self.roster_from_people(context.people(), context.local_npub.as_deref()),
            context.property_types.clone(),
            self.plugin_registry().unavailable_note_properties(),
        )
    }

    pub fn property_registry_locked(
        store: &impl crate::checkpoint::CheckpointRead,
    ) -> Result<HashMap<String, String>> {
        if !store.contains(crate::property_schema::PROPERTY_SCHEMA_ROOM)? {
            return Ok(HashMap::new());
        }
        let checkpoint = store.load(crate::property_schema::PROPERTY_SCHEMA_ROOM)?;
        Ok(crate::property_schema::read_property_registry_wire(
            &checkpoint.document,
        ))
    }

    pub(crate) fn roster_from_people(
        &self,
        roster: Option<&People>,
        local_npub: Option<&str>,
    ) -> Option<PeerRoster> {
        roster.map(|roster| {
            if roster.is_nostr_group() {
                let current_member_id = roster
                    .npub_for_endpoint(&self.peer.endpoint_id())
                    .map(str::to_owned)
                    .or_else(|| local_npub.map(str::to_owned));
                let mut endpoints_by_npub =
                    std::collections::BTreeMap::<String, Vec<String>>::new();
                for (endpoint, npub) in &roster.nostr_peers {
                    if roster.is_active_npub(npub) {
                        endpoints_by_npub
                            .entry(npub.clone())
                            .or_default()
                            .push(endpoint.to_string());
                    }
                }
                let active_map = &roster.nostr_member_active;
                let members = roster
                    .nostr_members
                    .values()
                    .map(|member| {
                        let active = active_map.get(&member.npub).copied().unwrap_or(false);
                        let endpoints = endpoints_by_npub.remove(&member.npub).unwrap_or_default();
                        PeerPerson {
                            id: member.npub.clone(),
                            name: member.name.clone(),
                            detail: member.detail.clone(),
                            active,
                            hidden: false,
                            avatar: None,
                            endpoints,
                        }
                    })
                    .collect();
                return PeerRoster {
                    current_member_id,
                    members,
                };
            }
            let current_member_id = roster
                .peers
                .get(&self.peer.endpoint_id())
                .and_then(|peer| peer.person)
                .map(|id| id.to_string());
            let mut endpoints_by_person = std::collections::BTreeMap::<Uuid, Vec<String>>::new();
            for peer in roster.peers.values() {
                if let Some(person_id) = peer.person
                    && roster.is_active_peer(&peer.endpoint)
                {
                    endpoints_by_person
                        .entry(person_id)
                        .or_default()
                        .push(peer.endpoint.to_string());
                }
            }
            let avatars = &roster.avatars;
            let revoked = &roster.revoked_people;
            let hidden = &roster.hidden_people;
            let members = roster
                .people
                .values()
                .map(|person| {
                    let active = !revoked.contains(&person.id);
                    let is_hidden = hidden.contains(&person.id);
                    let avatar = avatars.get(&person.id).cloned();
                    let endpoints = endpoints_by_person.remove(&person.id).unwrap_or_default();
                    PeerPerson {
                        id: person.id.to_string(),
                        name: person.name.clone(),
                        detail: person.detail.clone(),
                        active,
                        hidden: is_hidden,
                        avatar,
                        endpoints,
                    }
                })
                .collect();
            PeerRoster {
                current_member_id,
                members,
            }
        })
    }

    pub fn property_read_context(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
    ) -> Result<PropertyReadContext> {
        Ok(PropertyReadContext {
            local_npub: crate::group_mobile::load_store_nostr_keypair(store).map(|key| key.npub()),
            presence: self
                .peer
                .presence
                .group_summaries()
                .into_iter()
                .map(|summary| (summary.room.clone(), summary))
                .collect(),
            people: GroupMobile::people(store)?,
            property_types: Self::property_registry_locked(store)?,
            preloaded_plugin_props: None,
        })
    }

    pub fn property_read_context_preloaded(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
    ) -> Result<PropertyReadContext> {
        let mut context = self.property_read_context(store)?;
        let mut by_room: HashMap<String, Vec<crate::search_index::IndexedPluginProperty>> =
            HashMap::new();
        for prop in store.read_all_indexed_plugin_properties()? {
            by_room.entry(prop.room.clone()).or_default().push(prop);
        }
        context.preloaded_plugin_props = Some(by_room);
        Ok(context)
    }

    fn resolve_note_properties_with_metadata(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        context: &PropertyReadContext,
        room: &str,
        markdown: &str,
        history: history::NoteMetadata,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        history::NoteMetadata,
    )> {
        let registry = self.plugin_registry();
        let mut plugin_properties = HashMap::new();
        if let Some(preloaded) = &context.preloaded_plugin_props {
            if let Some(props) = preloaded.get(room) {
                for property in props {
                    plugin_properties
                        .entry(property.key.clone())
                        .or_insert_with(|| property.value.clone());
                }
            }
        } else {
            for property in store.read_indexed_plugin_properties_for_rooms(&[room], false)? {
                plugin_properties
                    .entry(property.key)
                    .or_insert(property.value);
            }
        }
        let properties = crate::property_schema::resolve_note_properties(
            markdown,
            &plugin_properties,
            context
                .presence
                .get(room)
                .map(|summary| summary.properties())
                .unwrap_or_default(),
            &history,
            registry,
            &context.property_types,
        );
        Ok((properties, history))
    }

    pub(crate) fn project_indexed_note_properties(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        context: &PropertyReadContext,
        room: &str,
        indexed: &crate::search_index::IndexedNoteContent,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        history::NoteMetadata,
    )> {
        let history = history::resolve_indexed_note_metadata(
            indexed.created_at_ms,
            indexed.updated_at_ms,
            &indexed.created_by,
            &indexed.created_by_commit,
            &indexed.updated_by,
            store.author(),
            Some(self.peer.endpoint_id()),
            context.local_npub.as_deref(),
            context.people.as_ref(),
        );
        self.resolve_note_properties_with_metadata(store, context, room, &indexed.markdown, history)
    }

    pub fn project_note_properties(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        context: &PropertyReadContext,
        room: &str,
        markdown: &str,
        document: &loro::LoroDoc,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        history::NoteMetadata,
    )> {
        let history = history::extract_note_metadata_with_local_npub(
            document,
            store.author(),
            Some(self.peer.endpoint_id()),
            context.local_npub.as_deref(),
            context.people.as_ref(),
        );
        self.resolve_note_properties_with_metadata(store, context, room, markdown, history)
    }

    fn read_asset_metas(&self) -> Result<Vec<PeerAssetMeta>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read assets"))?;
        if !store.contains(ASSETS_ROOM)? {
            return Ok(Vec::new());
        }
        let blobs = store.blob_store().clone();
        let checkpoint = store.load(ASSETS_ROOM)?;
        let catalog = AssetsCatalog::load(&checkpoint.document)?;
        let mut metas = Vec::new();
        for entry in catalog.entries() {
            // O(1) hardlink/inode check under `<state_dir>/.views/<hex>/<file_name>` so
            // OS viewers preserve filename and extension (for MIME resolution) without
            // hashing during workspace reload.
            let local_path = blobs
                .materialize_for_asset(&entry.path, &entry.blake3_hash)?
                .map(|p| p.to_string_lossy().into_owned());
            metas.push(PeerAssetMeta {
                path: entry.path.as_str().to_owned(),
                blake3_hash: entry.blake3_hex(),
                byte_len: entry.byte_len,
                kind: entry.path.kind().into(),
                local_path,
            });
        }
        Ok(metas)
    }

    fn resolve_local_asset_path(&self, raw_path: &str) -> Result<Option<String>> {
        let path = AssetPath::parse(raw_path)?;
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read asset"))?;
        if !store.contains(ASSETS_ROOM)? {
            return Ok(None);
        }
        let blobs = store.blob_store().clone();
        let catalog = AssetsCatalog::load(&store.load(ASSETS_ROOM)?.document)?;
        match catalog
            .entries()
            .find(|entry| entry.path.comparison_key() == path.comparison_key())
        {
            Some(entry) => Ok(blobs
                .materialize_for_asset(&entry.path, &entry.blake3_hash)?
                .map(|p| p.to_string_lossy().into_owned())),
            None => Ok(None),
        }
    }

    fn import_asset_file(
        &self,
        src_file_path: &str,
        raw_target_path: &str,
    ) -> Result<PeerAssetMeta> {
        let target = AssetPath::parse(raw_target_path)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not save asset"))?;
        let (_, hash, byte_len) = store.with_local_origin(Some(self.origin_id), |store| {
            workspace_ops::import_asset_from_file(
                store,
                self.folder.as_deref(),
                Path::new(src_file_path),
                &target,
            )
        })?;
        let local_path = store
            .blob_store()
            .materialize_for_asset(&target, &hash)?
            .map(|p| p.to_string_lossy().into_owned());
        Ok(PeerAssetMeta {
            path: target.as_str().to_owned(),
            blake3_hash: blake3::Hash::from_bytes(hash).to_hex().to_string(),
            byte_len,
            kind: target.kind().into(),
            local_path,
        })
    }

    fn read_note_changes(&self, raw_path: &str) -> Result<Vec<PeerNoteChange>> {
        let path = WorkspacePath::parse(raw_path)?;
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read note changes"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(Vec::new());
        }
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let Some(entry) = catalog
            .entries()
            .find(|entry| entry.path.comparison_key() == path.comparison_key())
        else {
            return Ok(Vec::new());
        };
        let room = format!("note/{}", entry.document);
        if !store.contains(&room)? {
            return Ok(Vec::new());
        }
        let checkpoint = store.load(&room)?;
        let people = GroupMobile::people(&store)?;
        let changes = history::extract_note_changes(
            &checkpoint.document,
            store.author(),
            self.peer.endpoint_id(),
            people.as_ref(),
        )?;
        Ok(changes
            .into_iter()
            .map(|change| PeerNoteChange {
                id: change.id,
                timestamp_ms: change.timestamp_ms,
                author_id: change.author_id,
                author_name: change.author_name,
                agent_session_id: change.agent_session_id,
                agent_session_title: change.agent_session_title,
                actor_system: change.actor_system,
                actor_id: change.actor_id,
                actor_handle: change.actor_handle,
                is_local_device: change.is_local_device,
                is_folder_sync: change.is_folder_sync,
                is_restore: change.is_restore,
                markdown: change.markdown,
                previous_markdown: change.previous_markdown,
                added_lines: change.added_lines,
                removed_lines: change.removed_lines,
                edit_targets: change.edit_targets,
            })
            .collect())
    }

    fn apply_note_edit_inner(
        &self,
        raw_path: &str,
        snapshot: PeerNoteEditSnapshot,
        markdown: &str,
    ) -> Result<PeerNoteEditResult> {
        let path = WorkspacePath::parse(raw_path)?;
        if let Some(folder) = &self.folder {
            folder.validate_writable_note(&path, markdown)?;
        }
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let people = GroupMobile::people(&store)?;
        if let Some(people) = &people {
            ensure!(
                people.is_active_peer(&self.peer.endpoint_id()),
                "workspace approval is required"
            );
        }
        if snapshot.base.note_id.is_nil() {
            let draft = store
                .read_draft(&path)?
                .context("draft note no longer exists")?;
            ensure!(draft.path == path.as_str(), "note path changed");
            if snapshot.markdown != markdown {
                store.save_draft(&path, markdown, unix_timestamp_ms())?;
            }
            return Ok(PeerNoteEditResult {
                snapshot: local_draft_edit_snapshot(markdown),
                updated_backlinks: Vec::new(),
            });
        }
        let entry = published_note_entry(&store, &path)?;
        ensure!(entry.document == snapshot.base.note_id, "note was replaced");
        let room = format!("note/{}", entry.document);
        if let Some(folder) = &self.folder
            && store.projection(&room)?.is_some_and(|job| job.pending)
        {
            let current = store.load(&room)?;
            let _ = FolderProjection::new(&mut store, folder)
                .project_or_reconcile_room_at_path_no_checked_sync(&room, &path, &current)?;
            ensure!(
                published_note_entry(&store, &path)?.document == entry.document,
                "note was replaced"
            );
        }
        let checkpoint = store.load(&room)?;
        let before_markdown = checkpoint.document.get_text("content").to_string();
        crate::workspace::apply_note_edit_at_version(
            &mut store,
            &checkpoint.document,
            &snapshot.base.version,
            Some(&snapshot.markdown),
            markdown,
            unix_timestamp_ms(),
        )?;
        if snapshot.markdown == markdown {
            return Ok(PeerNoteEditResult {
                snapshot: editor_note_snapshot(entry.document, &checkpoint.document),
                updated_backlinks: Vec::new(),
            });
        }
        let (final_snapshot, applied) = store.with_local_origin(
            Some(self.origin_id),
            |store| -> Result<(PeerNoteEditSnapshot, Vec<(WorkspacePath, String)>)> {
                let final_snapshot = if let Some(folder) = &self.folder {
                    folder.validate_writable_note(
                        &path,
                        &crate::workspace::read_note_content(&checkpoint.document),
                    )?;
                    FolderProjection::new(store, folder).commit_editor_note(
                        &room,
                        &path,
                        &checkpoint,
                        &[(room.as_str(), &checkpoint)],
                    )?;
                    if let Ok(projected) = store.load(&room) {
                        editor_note_snapshot(entry.document, &projected.document)
                    } else {
                        editor_note_snapshot(entry.document, &checkpoint.document)
                    }
                } else {
                    store.save_all(&[(&room, &checkpoint)])?;
                    editor_note_snapshot(entry.document, &checkpoint.document)
                };
                let after_markdown = final_snapshot.markdown.clone();
                let planned = crate::workspace_ops::plan_checked_sync_updates(
                    store,
                    &[(path.clone(), Some(before_markdown), after_markdown)],
                    &std::collections::BTreeMap::new(),
                )?;
                let applied = crate::workspace_ops::apply_checked_sync_updates(
                    store,
                    self.folder.as_deref(),
                    &planned,
                )?;
                Ok((final_snapshot, applied))
            },
        )?;
        let updated_backlinks = applied
            .into_iter()
            .map(|(p, md)| PeerNoteWrite {
                path: p.as_str().to_owned(),
                markdown: md,
            })
            .collect();
        Ok(PeerNoteEditResult {
            snapshot: final_snapshot,
            updated_backlinks,
        })
    }

    fn save_notes(&self, notes: &[(String, String)]) -> Result<Vec<PeerNoteWrite>> {
        self.save_and_delete_notes(notes, &[])
    }

    fn mark_note_saved_inner(&self, raw_path: &str) -> Result<()> {
        let path = WorkspacePath::parse(raw_path)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not mark note saved"))?;
        let people = GroupMobile::people(&store)?;
        if let Some(people) = &people {
            ensure!(
                people.is_active_peer(&self.peer.endpoint_id()),
                "workspace approval is required"
            );
        }
        let published_entry = if store.contains(CATALOG_ROOM)? {
            Catalog::load(&store.load(CATALOG_ROOM)?.document)?
                .entries()
                .find(|entry| entry.path.comparison_key() == path.comparison_key())
        } else {
            None
        };
        let Some(entry) = published_entry else {
            if store.read_draft(&path)?.is_some() {
                return Ok(());
            }
            anyhow::bail!("note not found: {}", path.as_str());
        };
        let room = format!("note/{}", entry.document);
        ensure!(store.contains(&room)?, "note room not found: {room}");
        let checkpoint = store.load(&room)?;
        let pre_save_version = checkpoint.document.oplog_vv().encode();
        let prev_saved = history::note_last_saved_ms(&checkpoint.document).unwrap_or(0);
        let now_ms = unix_timestamp_ms().max(prev_saved.saturating_add(1)).max(1);
        checkpoint
            .document
            .get_map("note")
            .insert("last_saved_ms", now_ms)?;
        checkpoint
            .document
            .set_next_commit_message(USER_SAVE_COMMIT_MESSAGE);
        checkpoint.document.commit();
        let updated_projection = store.projection(&room)?.and_then(|mut job| {
            if !job.pending && job.expected_version == pre_save_version {
                job.expected_version = checkpoint.document.oplog_vv().encode();
                Some(job)
            } else {
                None
            }
        });
        store.with_local_origin(Some(self.origin_id), |store| {
            store.save_with_projection(&[(room.as_str(), &checkpoint)], updated_projection.as_ref())
        })?;
        Ok(())
    }

    fn save_and_delete_notes(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
    ) -> Result<Vec<PeerNoteWrite>> {
        self.save_notes_with_message(notes, deletes, None)
    }

    fn save_notes_with_message(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
    ) -> Result<Vec<PeerNoteWrite>> {
        let (_, updated_backlinks) = self.save_notes_inner(notes, deletes, commit_message, &[])?;
        Ok(updated_backlinks)
    }

    fn save_notes_inner(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
        conditions: &[(&str, NoteWriteCondition<'_>)],
    ) -> Result<(bool, Vec<PeerNoteWrite>)> {
        let (outcome, backlinks) = self.save_note_write_plan(
            notes,
            deletes,
            commit_message,
            conditions,
            Some(self.origin_id),
        )?;
        Ok((!matches!(outcome, NoteWriteOutcome::Rejected), backlinks))
    }

    fn save_note_write_plan(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
        conditions: &[(&str, NoteWriteCondition<'_>)],
        local_origin: Option<u64>,
    ) -> Result<(NoteWriteOutcome, Vec<PeerNoteWrite>)> {
        let parsed_deletes: Vec<WorkspacePath> = deletes
            .iter()
            .map(|raw_path| WorkspacePath::parse(raw_path))
            .collect::<Result<Vec<_>>>()?;
        let parsed_notes: Vec<(WorkspacePath, &str)> = notes
            .iter()
            .map(|(raw_path, markdown)| {
                let path = WorkspacePath::parse(raw_path)?;
                if let Some(folder) = &self.folder {
                    folder.validate_writable_note(&path, markdown)?;
                }
                Ok((path, markdown.as_str()))
            })
            .collect::<Result<Vec<_>>>()?;

        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not save notes"))?;
        store.with_local_origin(local_origin, |store| {
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let mut catalog = Catalog::load(&catalog_doc.document)?;
            let people = GroupMobile::people(store)?;
            if !conditions.is_empty()
                && let Some(people) = &people
            {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let outcome = NoteWriteOutcome::Saved;
            if parsed_deletes.is_empty() && !parsed_notes.is_empty() {
                let published_claims = catalog.claims();
                let all_local_drafts = parsed_notes.iter().all(|(path, _)| {
                    !published_claims.contains_key(&path.comparison_key())
                        && store.read_draft(path).ok().flatten().is_some()
                });
                if all_local_drafts {
                    for (raw_path, condition) in conditions {
                        let path = WorkspacePath::parse(raw_path)?;
                        let draft = store.read_draft(&path)?;
                        let allowed = match (condition, draft) {
                            (NoteWriteCondition::Unchanged(expected), Some(draft)) => {
                                draft.markdown == *expected
                            }
                            (NoteWriteCondition::EditorBase(snapshot), Some(draft))
                                if snapshot.base.note_id.is_nil() =>
                            {
                                draft.markdown == snapshot.markdown
                            }
                            _ => false,
                        };
                        if !allowed {
                            return Ok((NoteWriteOutcome::Rejected, Vec::new()));
                        }
                    }
                    let now_ms = unix_timestamp_ms();
                    for (path, markdown) in parsed_notes {
                        store.save_draft(&path, markdown, now_ms)?;
                    }
                    return Ok((outcome, Vec::new()));
                }
            }
            for (raw_path, condition) in conditions {
                let path = WorkspacePath::parse(raw_path)?;
                let key = path.comparison_key();
                let matching: Vec<CatalogEntry> = catalog
                    .entries()
                    .filter(|entry| entry.path.comparison_key() == key)
                    .collect();
                let first = matching.first();
                let has_collision = matching.len() > 1;
                let allowed = match (condition, first) {
                    (NoteWriteCondition::Missing, None) => true,
                    (NoteWriteCondition::Unchanged(expected), Some(entry))
                        if entry.path == path && !has_collision =>
                    {
                        let room = format!("note/{}", entry.document);
                        store.contains(&room)?
                            && store.load(&room)?.document.get_text("content").to_string()
                                == *expected
                    }
                    (NoteWriteCondition::EditorBase(snapshot), Some(entry))
                        if entry.path == path
                            && entry.document == snapshot.base.note_id
                            && !has_collision =>
                    {
                        let room = format!("note/{}", entry.document);
                        store.contains(&room)?
                            && store.load(&room)?.document.get_text("content").to_string()
                                == snapshot.markdown
                    }
                    (
                        NoteWriteCondition::ExclusiveLink {
                            source,
                            replacement,
                        },
                        _,
                    ) => workspace_ops::solely_linked_notes(&*store, source, Some(replacement))?
                        .contains(&path),
                    _ => false,
                };
                if !allowed {
                    return Ok((NoteWriteOutcome::Rejected, Vec::new()));
                }
            }
            let linked_source = conditions
                .iter()
                .find_map(|(_, condition)| match condition {
                    NoteWriteCondition::ExclusiveLink {
                        source,
                        replacement,
                    } => Some((*source, *replacement)),
                    _ => None,
                });
            let deleted_assets = if let Some((source, replacement)) = linked_source {
                workspace_ops::plan_linked_deletion_assets(
                    &store,
                    source,
                    replacement,
                    &parsed_deletes,
                )?
            } else {
                None
            };
            let _ = crate::workspace_ops::resolve_catalog_conflicts_in_doc(
                store,
                &catalog_doc,
                &mut catalog,
            )?;
            let catalog_version = catalog_doc.document.oplog_vv();
            let mut claims = catalog.claims();
            let mut deleted_entries = Vec::new();
            let mut moved_disk_paths: Vec<(String, WorkspacePath)> = Vec::new();
            let mut pending_delete_primaries: Vec<CatalogEntry> = Vec::new();
            for path in &parsed_deletes {
                let key = path.comparison_key();
                if let Some(matches) = claims.remove(&key) {
                    let mut iter = matches.into_iter();
                    if let Some(primary) = iter.next() {
                        pending_delete_primaries.push(primary);
                    }
                    for extra in iter {
                        let old_room = format!("note/{}", extra.document);
                        catalog.delete(&catalog_doc.document, extra.document)?;
                        catalog.record_delete(extra.document);
                        deleted_entries.push((old_room, extra.path));
                    }
                }
            }
            // Pair deleted primary notes with newly created writes in the same batch so
            // `Catalog::move_path` preserves UUID, prose history, `created_at_ms`, `created_by`,
            // and sibling `plugin/<note_uuid>` sidecar data atomically in place.
            let mut matched_moves: HashMap<String, workspace_ops::DeletedNoteMoveCandidate> =
                HashMap::new();
            if !pending_delete_primaries.is_empty() {
                let mut seen_new_keys = HashSet::new();
                let mut new_writes: Vec<(WorkspacePath, String)> = Vec::new();
                for (path, markdown) in &parsed_notes {
                    let key = path.comparison_key();
                    if !claims.contains_key(&key) && seen_new_keys.insert(key) {
                        let content_hash = blake3::hash(markdown.as_bytes()).to_hex().to_string();
                        new_writes.push((path.clone(), content_hash));
                    }
                }
                if !new_writes.is_empty() {
                    let candidates: Vec<workspace_ops::DeletedNoteMoveCandidate> =
                        pending_delete_primaries
                            .iter()
                            .map(|entry| {
                                let old_room = format!("note/{}", entry.document);
                                let content_hash = store
                                    .load(&old_room)
                                    .ok()
                                    .map(|cp| {
                                        let text = cp.document.get_text("content").to_string();
                                        blake3::hash(text.as_bytes()).to_hex().to_string()
                                    })
                                    .unwrap_or_default();
                                workspace_ops::DeletedNoteMoveCandidate {
                                    document: entry.document,
                                    path: entry.path.clone(),
                                    content_hash,
                                }
                            })
                            .collect();
                    matched_moves =
                        workspace_ops::match_implicit_note_moves(&candidates, &new_writes);
                }
            }
            let matched_doc_ids: HashSet<Uuid> =
                matched_moves.values().map(|cand| cand.document).collect();
            for entry in pending_delete_primaries {
                if !matched_doc_ids.contains(&entry.document) {
                    let old_room = format!("note/{}", entry.document);
                    catalog.delete(&catalog_doc.document, entry.document)?;
                    catalog.record_delete(entry.document);
                    deleted_entries.push((old_room, entry.path));
                }
            }
            for (path, _) in &parsed_notes {
                let key = path.comparison_key();
                if let Some(cand) = matched_moves.remove(&key) {
                    if cand.path != *path {
                        catalog.move_path(
                            &catalog_doc.document,
                            cand.document,
                            path,
                            commit_message,
                        )?;
                        catalog.record_move(cand.document, path.clone());
                        moved_disk_paths.push((format!("note/{}", cand.document), cand.path));
                    }
                    claims.entry(key).or_default().push(CatalogEntry {
                        document: cand.document,
                        path: path.clone(),
                    });
                }
            }
            let mut changed = Vec::with_capacity(parsed_notes.len());
            let mut edited_for_checked_sync: Vec<(WorkspacePath, Option<String>, String)> =
                Vec::with_capacity(parsed_notes.len());
            let now_ms = unix_timestamp_ms();
            for (path, markdown) in parsed_notes {
                let key = path.comparison_key();
                let existing = claims
                    .get(&key)
                    .and_then(|matches| matches.first())
                    .cloned();
                let id = if let Some(entry) = existing {
                    if entry.path == path {
                        entry.document
                    } else {
                        // Case-only rename without an explicit delete entry: update path in place
                        // so UUID, history, `created_by`, and `plugin/<note_uuid>` survive.
                        catalog.move_path(
                            &catalog_doc.document,
                            entry.document,
                            &path,
                            commit_message,
                        )?;
                        catalog.record_move(entry.document, path.clone());
                        if let Some(group) = claims.get_mut(&key) {
                            for item in group.iter_mut() {
                                if item.document == entry.document {
                                    item.path = path.clone();
                                }
                            }
                        }
                        moved_disk_paths.push((format!("note/{}", entry.document), entry.path));
                        entry.document
                    }
                } else {
                    let id = Uuid::new_v4();
                    catalog.insert(&catalog_doc.document, id, &path)?;
                    catalog.record_insert(id, path.clone());
                    claims.entry(key).or_default().push(CatalogEntry {
                        document: id,
                        path: path.clone(),
                    });
                    id
                };
                let room = format!("note/{id}");
                let checkpoint = store.load(&room)?;
                let before_markdown = (!checkpoint.document.oplog_vv().is_empty())
                    .then(|| checkpoint.document.get_text("content").to_string());
                if checkpoint.document.oplog_vv().is_empty() {
                    // Even an empty note needs a CRDT operation to transfer its existence.
                    let note_map = checkpoint.document.get_map("note");
                    note_map.insert("created", true)?;
                    note_map.insert("created_at_ms", now_ms)?;
                    let creator_npub = crate::group_mobile::load_store_nostr_keypair(store)
                        .map(|k| k.npub())
                        .or_else(|| {
                            GroupMobile::people(store).ok().flatten().and_then(|p| {
                                p.npub_for_endpoint(&self.peer.endpoint_id())
                                    .map(str::to_owned)
                            })
                        });
                    if let Some(npub) = creator_npub {
                        note_map.insert("created_by", npub)?;
                    }
                }
                checkpoint
                    .document
                    .get_map("note")
                    .insert("updated_at_ms", now_ms)?;
                checkpoint
                    .document
                    .get_text("content")
                    .update(markdown, Default::default())
                    .context("update Markdown")?;
                if let Some(message) = commit_message {
                    checkpoint.document.set_next_commit_message(message);
                }
                checkpoint.document.commit();
                edited_for_checked_sync.push((path.clone(), before_markdown, markdown.to_owned()));
                changed.push((room, path, checkpoint));
            }
            let mut writes: Vec<_> = changed
                .iter()
                .map(|(room, _, checkpoint)| (room.as_str(), checkpoint))
                .collect();
            if catalog_doc.document.oplog_vv() != catalog_version {
                writes.push((CATALOG_ROOM, &catalog_doc));
            }
            if let Some(assets) = &deleted_assets {
                writes.push((ASSETS_ROOM, &assets.checkpoint));
            }
            if writes.is_empty() {
                return Ok((outcome, Vec::new()));
            }
            let mut extra_reconciled: Vec<PeerNoteWrite> = Vec::new();
            if linked_source.is_some()
                && let Some(folder) = &self.folder
            {
                let (room, path, checkpoint) = changed.first().context("missing linked write")?;
                FolderProjection::new(store, folder)
                    .commit_editor_note(room, path, checkpoint, &writes)?;
            } else {
                store.save_all(&writes)?;
                if let Some(folder) = &self.folder {
                    let mut projection = FolderProjection::new(store, folder);
                    if !deleted_entries.is_empty() {
                        for (room, entry_path) in &deleted_entries {
                            if !claims.contains_key(&entry_path.comparison_key()) {
                                projection.remove_deleted_note(room, entry_path)?;
                            }
                        }
                    }
                    for (room, old_path) in &moved_disk_paths {
                        projection.remove_deleted_note(room, old_path)?;
                    }
                    for (room, path, checkpoint) in &changed {
                        let conflict_count = claims.get(&path.comparison_key()).map_or(0, Vec::len);
                        ensure!(conflict_count == 1, "conflicting workspace paths");
                        if let Some(reconciled) = projection
                            .project_or_reconcile_room_at_path_no_checked_sync(
                                room, path, checkpoint,
                            )?
                        {
                            if let Some(entry) = edited_for_checked_sync
                                .iter_mut()
                                .find(|(p, _, _)| p == path)
                            {
                                entry.2 = reconciled.clone();
                            }
                            extra_reconciled.push(PeerNoteWrite {
                                path: path.as_str().to_owned(),
                                markdown: reconciled,
                            });
                        }
                    }
                }
            }
            if linked_source.is_some() {
                if let Some(assets) = deleted_assets {
                    assets.remove_materialized(store, self.folder.as_deref());
                }
                if let Some(folder) = &self.folder {
                    let mut projection = FolderProjection::new(store, folder);
                    for (room, path) in deleted_entries {
                        let _ = projection.remove_deleted_note(&room, &path);
                    }
                }
                let _ = workspace_ops::reconcile_deleted_layout_paths(
                    store,
                    self.folder.as_deref(),
                    deletes,
                );
                return Ok((outcome, Vec::new()));
            }
            let planned = crate::workspace_ops::plan_checked_sync_updates(
                store,
                &edited_for_checked_sync,
                &std::collections::BTreeMap::new(),
            )?;
            let applied = crate::workspace_ops::apply_checked_sync_updates(
                store,
                self.folder.as_deref(),
                &planned,
            )?;
            let mut updated_backlinks = extra_reconciled;
            for (p, md) in applied {
                updated_backlinks.push(PeerNoteWrite {
                    path: p.as_str().to_owned(),
                    markdown: md,
                });
            }
            Ok((outcome, updated_backlinks))
        })
    }
    pub(crate) fn pairing_group_preview(&self) -> Result<Option<group::Group>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        crate::pairing::read_pairing_group_preview(&store, self.peer.endpoint_id())
    }

    pub(crate) fn validate_pairing_commit_ready(&self) -> Result<()> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        group::validate_linked_device_issuer(&store, self.peer.endpoint_id())
    }

    pub(crate) fn revoke_linked_device_endpoint(&self, endpoint: iroh::EndpointId) -> Result<bool> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let removed =
            group::revoke_device_peers(&mut store, self.peer.endpoint_id(), None, Some(endpoint))?;
        drop(store);
        if removed {
            self.peer.nudge_sync();
        }
        Ok(removed)
    }

    pub(crate) fn commit_linked_device_peer(
        &self,
        device_id: Uuid,
        device_name: &str,
        device_class: Option<&str>,
        local_fixture: bool,
    ) -> Result<crate::pairing::PairedGroupBundle> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let local_route = if local_fixture {
            self.peer.local_route(&store)?
        } else {
            None
        };
        let (group, key, people_snapshot) = group::commit_linked_device_peer(
            &mut store,
            self.peer.endpoint_id(),
            device_id,
            device_name,
            device_class,
        )?;
        drop(store);
        self.peer.nudge_sync();
        Ok(crate::pairing::PairedGroupBundle {
            group_id: group.id,
            group_name: group.name,
            secret_key: key.to_bytes(),
            people_snapshot,
            local_route,
            is_active: true,
        })
    }
}

fn published_note_entry(store: &CheckpointStore, path: &WorkspacePath) -> Result<CatalogEntry> {
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    published_note_entry_in_catalog(store, &catalog, path)
}

fn published_note_entry_in_catalog(
    store: &CheckpointStore,
    catalog: &Catalog,
    path: &WorkspacePath,
) -> Result<CatalogEntry> {
    let matching: Vec<CatalogEntry> = catalog
        .entries()
        .filter(|entry| entry.path.comparison_key() == path.comparison_key())
        .collect();
    let entry = matching.first().context("note no longer exists")?.clone();
    ensure!(
        entry.path == *path && matching.len() == 1,
        "note path changed"
    );
    ensure!(
        store.contains(&format!("note/{}", entry.document))?,
        "note room is missing"
    );
    Ok(entry)
}

fn local_draft_edit_snapshot(markdown: &str) -> PeerNoteEditSnapshot {
    PeerNoteEditSnapshot {
        base: Arc::new(PeerNoteEditBase {
            note_id: Uuid::nil(),
            version: loro::VersionVector::default(),
        }),
        markdown: markdown.to_owned(),
    }
}

fn editor_note_snapshot(note_id: Uuid, doc: &loro::LoroDoc) -> PeerNoteEditSnapshot {
    PeerNoteEditSnapshot {
        base: Arc::new(PeerNoteEditBase {
            note_id,
            version: doc.oplog_vv(),
        }),
        markdown: crate::workspace::read_note_content(doc),
    }
}

fn collect_linked_devices(
    store: &CheckpointStore,
    own_endpoint: iroh::EndpointId,
) -> Result<Vec<PeerDevice>> {
    let Some(roster) = GroupMobile::people(store)? else {
        return Ok(Vec::new());
    };
    let Some(current_person) = roster.peers.get(&own_endpoint).and_then(|peer| peer.person) else {
        return Ok(Vec::new());
    };
    let devices = roster
        .peers
        .values()
        .filter(|peer| peer.person == Some(current_person) && roster.is_active_peer(&peer.endpoint))
        .map(|peer| PeerDevice {
            endpoint: peer.endpoint.to_string(),
            device_id: peer.device_id.map(|id| id.to_string()),
            device_name: peer.device_name.clone(),
            device_class: peer.device_class.clone(),
            is_current_endpoint: peer.endpoint == own_endpoint,
        })
        .collect();
    Ok(devices)
}

fn endpoint_id_from_store(store: &CheckpointStore) -> Result<Option<iroh::EndpointId>> {
    let Some(bytes) = store.setting("endpoint_key")? else {
        return Ok(None);
    };
    let arr: [u8; 32] = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?;
    Ok(Some(iroh::SecretKey::from_bytes(&arr).public()))
}

#[uniffi::export]
pub fn linked_devices_at_state_path(state_path: String) -> Result<Vec<PeerDevice>, WorkspaceError> {
    let store = CheckpointStore::open(Path::new(&state_path)).map_err(|_| WorkspaceError::Open)?;
    let Some(own) = endpoint_id_from_store(&store).map_err(|_| WorkspaceError::Read)? else {
        return Ok(Vec::new());
    };
    collect_linked_devices(&store, own).map_err(|_| WorkspaceError::Read)
}

#[uniffi::export]
pub fn remove_device_at_state_path(
    state_path: String,
    device_id: Option<String>,
    endpoint: Option<String>,
) -> Result<bool, WorkspaceError> {
    let parsed_id = device_id
        .as_deref()
        .map(Uuid::parse_str)
        .transpose()
        .map_err(|_| WorkspaceError::Save)?;
    let parsed_ep = endpoint
        .as_deref()
        .map(str::parse::<iroh::EndpointId>)
        .transpose()
        .map_err(|_| WorkspaceError::Save)?;
    let mut store =
        CheckpointStore::open(Path::new(&state_path)).map_err(|_| WorkspaceError::Open)?;
    let Some(own) = endpoint_id_from_store(&store).map_err(|_| WorkspaceError::Read)? else {
        return Ok(false);
    };
    let removed = group::revoke_device_peers(&mut store, own, parsed_id, parsed_ep)
        .map_err(|_| WorkspaceError::Save)?;
    if removed {
        drop(store);
        crate::group_mobile::spawn_or_run_people_propagation(Path::new(&state_path).to_path_buf());
    }
    Ok(removed)
}

fn unix_timestamp_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod presence_lock_free_tests {
    use super::*;

    #[test]
    fn presence_open_note_and_preview_ack_never_lock_checkpoint_store() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let notes = Arc::new(LocalNotes::open(
            temp.path()
                .join("notes.sqlite")
                .to_string_lossy()
                .into_owned(),
        )?);
        notes.save_note("home.md".into(), "# Home\nHello world\n".into())?;
        let note = notes
            .notes()?
            .into_iter()
            .find(|n| n.path == "home.md")
            .context("missing home.md")?;
        let note_id = note.note_id;
        let room = crate::workspace::note_room(Uuid::parse_str(&note_id)?);

        // Hold the CheckpointStore mutex across all presence calls so any attempt
        // to acquire `self.store` from `set_open_note` or `publish_external`
        // would block and fail the bounded timeout below.
        let _store_guard = notes.store.lock().unwrap();

        let (done_tx, done_rx) = std::sync::mpsc::channel();
        let notes_for_thread = Arc::clone(&notes);
        let note_id_for_thread = note_id.clone();
        let room_for_thread = room.clone();
        let handle = std::thread::spawn(move || {
            notes_for_thread.set_open_note(
                Some(note_id_for_thread.clone()),
                "Alex".into(),
                true,
                Some(1),
                Some(4),
            );
            notes_for_thread
                .peer
                .presence
                .publish_external(
                    room_for_thread.clone(),
                    "mosaico".into(),
                    "agent-1".into(),
                    "Agent".into(),
                    PresenceActivity::Editing,
                    Duration::from_secs(30),
                )
                .expect("publish external presence");

            // Invalid note_ids are safe no-ops / clears without locking store.
            notes_for_thread.set_open_note(
                Some("not-a-uuid".into()),
                "Alex".into(),
                false,
                None,
                None,
            );
            let _ = done_tx.send(());
        });

        done_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("presence calls must not wait on CheckpointStore mutex");
        handle.join().expect("presence test thread panicked");
        Ok(())
    }

    #[tokio::test]
    async fn subscribe_commit_revisions_filters_self_and_plugin_commits_and_emits_external()
    -> Result<()> {
        let temp = tempfile::tempdir()?;
        let state = temp.path().join("workspace.sqlite");
        let notes = Arc::new(LocalNotes::open(state.to_string_lossy().into_owned())?);
        let initial_seq = notes.commit_seq();

        // commit_seq() must be lock-free.
        {
            let _guard = notes.store.lock().unwrap();
            assert_eq!(notes.commit_seq(), initial_seq);
        }

        struct TestObserver {
            tx: tokio::sync::mpsc::UnboundedSender<u64>,
        }
        impl crate::subscription::RevisionObserver for TestObserver {
            fn on_revision(&self, revision: u64) {
                let _ = self.tx.send(revision);
            }
            fn on_closed(&self, _reason: crate::subscription::StreamCloseReason) {}
        }

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let subscription = notes
            .subscribe_commit_revisions(Arc::new(TestObserver { tx }))
            .await;
        // Let the spawned subscriber task settle on `rx.changed().await`.
        tokio::task::yield_now().await;

        // 1. Local UI writes on `self` (save_note, mark_note_saved) must NOT emit.
        notes.save_note("hello.md".into(), "# Hello\n".into())?;
        notes.mark_note_saved("hello.md".into())?;

        // 2. Plugin sidecar and plugin catalog writes must NOT emit.
        {
            let mut store = notes.store.lock().unwrap();
            let plugin_room = crate::plugins::note_data::plugin_data_room(Uuid::new_v4());
            let plugin_cp = store.load(&plugin_room)?;
            plugin_cp.document.get_map("p").insert("k", "v")?;
            plugin_cp.document.commit();
            store.save(&plugin_room, &plugin_cp)?;

            let catalog_cp = store.load(crate::plugins::note_data::PLUGIN_DATA_ROOM)?;
            catalog_cp.document.get_map("notes").insert("k", true)?;
            catalog_cp.document.commit();
            store.save(crate::plugins::note_data::PLUGIN_DATA_ROOM, &catalog_cp)?;
        }

        assert!(
            tokio::time::timeout(Duration::from_millis(150), rx.recv())
                .await
                .is_err(),
            "self writes and plugin sidecar writes must not emit on subscribe_commit_revisions"
        );

        // 3. A write from a second LocalNotes handle (different origin_id, e.g. spiti-host) MUST emit.
        let (_, second_handle) = LocalNotes::attach_live_peer(&state, None)
            .context("attach second live LocalNotes handle")?;
        assert_ne!(second_handle.origin_id(), notes.origin_id());
        second_handle.save_note("hello.md".into(), "# From second handle\n".into())?;
        let after_second = notes.commit_seq();

        let emitted = tokio::time::timeout(Duration::from_secs(2), rx.recv())
            .await
            .context("timed out waiting for commit revision from second handle")?
            .context("channel closed before second handle commit revision")?;
        assert_eq!(emitted, after_second);

        // 4. An external (origin=None) write interleaved with a local write on `self` MUST still emit.
        notes.save_note_with_agent_session(
            "hello.md".into(),
            "# From agent\n".into(),
            "session-1".into(),
            None,
        )?;
        notes.save_note("local-after-agent.md".into(), "# Local\n".into())?;
        let after_interleaved = notes.commit_seq();

        let mut saw_interleaved = false;
        while let Ok(Some(rev)) = tokio::time::timeout(Duration::from_millis(300), rx.recv()).await
        {
            if rev >= after_second + 1 && rev <= after_interleaved {
                saw_interleaved = true;
            }
        }
        assert!(
            saw_interleaved,
            "external commit interleaved with local write must emit on subscribe_commit_revisions"
        );

        subscription.cancel();
        Ok(())
    }

    #[test]
    fn read_note_markdown_returns_published_without_loro_decode_and_local_drafts() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let state = temp.path().join("workspace.sqlite");
        let notes = LocalNotes::open(state.to_string_lossy().into_owned())?;

        notes.save_note(
            "Projects/Spiti.md".into(),
            "# Spiti\nPublished body\n".into(),
        )?;
        notes.create_draft(
            String::new(),
            Some("scratch.md".into()),
            "scratch".into(),
            "# Scratch\nLocal draft\n".into(),
        )?;

        // Overwrite the note's Loro snapshot with invalid bytes so any LoroDoc decode fails
        // deterministically without relying on process-wide atomic counters under parallel tests.
        {
            let conn = rusqlite::Connection::open(&state)?;
            let updated = conn.execute(
                "UPDATE room_checkpoint SET snapshot = X'DEADBEEF' WHERE room LIKE 'note/%'",
                [],
            )?;
            assert_eq!(updated, 1);
        }

        assert_eq!(
            notes.read_note_markdown("Projects/Spiti.md".into())?,
            Some("# Spiti\nPublished body\n".to_owned())
        );
        assert_eq!(
            notes.read_note_markdown("/Projects/Spiti".into())?,
            Some("# Spiti\nPublished body\n".to_owned())
        );
        assert_eq!(
            notes.read_note_markdown("scratch.md".into())?,
            Some("# Scratch\nLocal draft\n".to_owned())
        );
        assert_eq!(
            notes.read_note_markdown("/scratch".into())?,
            Some("# Scratch\nLocal draft\n".to_owned())
        );
        assert_eq!(notes.read_note_markdown("/missing-note".into())?, None);
        Ok(())
    }

    #[tokio::test]
    async fn subscribe_commit_revisions_emits_on_blob_arrival() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let state = temp.path().join("workspace.sqlite");
        let notes = Arc::new(LocalNotes::open(state.to_string_lossy().into_owned())?);

        struct TestObserver {
            tx: tokio::sync::mpsc::UnboundedSender<u64>,
        }
        impl crate::subscription::RevisionObserver for TestObserver {
            fn on_revision(&self, revision: u64) {
                let _ = self.tx.send(revision);
            }
            fn on_closed(&self, _reason: crate::subscription::StreamCloseReason) {}
        }

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let subscription = notes
            .subscribe_commit_revisions(Arc::new(TestObserver { tx }))
            .await;
        tokio::task::yield_now().await;

        let seq = notes.store.lock().unwrap().record_blob_arrival()?;
        assert_eq!(notes.commit_seq(), seq);

        let emitted = tokio::time::timeout(Duration::from_secs(2), rx.recv())
            .await
            .context("timed out waiting for blob arrival revision")?
            .context("channel closed before blob arrival revision")?;
        assert_eq!(emitted, seq);

        subscription.cancel();
        Ok(())
    }

    #[test]
    fn read_note_markdown_prefers_exact_logical_published_note_over_normalized_draft() -> Result<()>
    {
        let temp = tempfile::tempdir()?;
        let state = temp.path().join("workspace.sqlite");
        let notes = LocalNotes::open(state.to_string_lossy().into_owned())?;

        notes.save_note(
            "projects/workout.md.md".into(),
            "# Workout.md\nPublished literal .md note\n".into(),
        )?;
        let draft = notes.create_draft(
            "projects".into(),
            Some("projects/workout.md".into()),
            "workout".into(),
            "# Workout\nLocal draft\n".into(),
        )?;
        assert_eq!(draft.path, "projects/workout.md");

        assert_eq!(
            notes.read_note_markdown("/projects/workout.md".into())?,
            Some("# Workout.md\nPublished literal .md note\n".to_owned())
        );
        assert_eq!(
            notes.read_note_markdown("/projects/workout".into())?,
            Some("# Workout\nLocal draft\n".to_owned())
        );
        assert_eq!(
            notes.read_note_markdown("projects/workout.md".into())?,
            Some("# Workout\nLocal draft\n".to_owned())
        );
        Ok(())
    }
}
